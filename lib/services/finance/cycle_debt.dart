import 'dart:collection';

import 'finance_engine.dart';

typedef DebtPortion = ({DateTime? originated, double remaining});

/// Replays the counted ledger, never the cumulative closing snapshots.
List<DebtPortion> outstandingDebt(
  FinanceEngine engine,
  String subject,
  double balance,
  Map<String, DateTime> archiveEnds,
) {
  if (balance <= 0) return const [];
  final opening = engine.opening[subject];
  var credit = 0.0;
  final lots = Queue<DebtPortion>();
  void charge(double amount, DateTime? date) {
    final used = amount < credit ? amount : credit;
    credit -= used;
    if (amount > used)
      lots.addLast((originated: date, remaining: amount - used));
  }

  void reduce(double amount, {DateTime? before}) {
    while (amount > 0 && lots.isNotEmpty) {
      final lot = lots.first;
      if (before != null &&
          lot.originated != null &&
          !lot.originated!.isBefore(before)) break;
      lots.removeFirst();
      if (lot.remaining > amount) {
        lots.addFirst(
            (originated: lot.originated, remaining: lot.remaining - amount));
        return;
      }
      amount -= lot.remaining;
    }
    if (before == null) credit += amount;
  }

  final base = opening?.base ?? 0;
  if (base > 0) charge(base, null);
  if (base < 0) credit = -base;
  final cutoff = opening?.cutoff ?? 0;
  final entries = engine.query(subject: subject).reversed;
  for (final tx in entries) {
    if (cutoff > 0 && (int.tryParse(tx.rawId) ?? 0) <= cutoff) continue;
    switch (tx.kind) {
      case FinKind.charge:
        charge(tx.amount, tx.wall);
      case FinKind.payment || FinKind.waiver:
        reduce(tx.amount);
      case FinKind.archivedDebt:
        reduce(tx.amount, before: archiveEnds['${tx.raw['archiveCycleId']}']);
      default:
        break;
    }
  }

  // Legacy balances may include adjustments whose provenance is unavailable.
  // Keep the authoritative balance and explicitly mark any undated remainder.
  final reconstructed = lots.fold(0.0, (sum, lot) => sum + lot.remaining);
  if (reconstructed > balance) reduce(reconstructed - balance);
  if (reconstructed < balance) {
    lots.addFirst((originated: null, remaining: balance - reconstructed));
  }
  return lots.toList(growable: false);
}

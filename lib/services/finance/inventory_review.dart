import 'finance_engine.dart';
import 'finance_time.dart';
import 'owner_reconciliation.dart';
import 'smart_workflow.dart';

enum InventoryClue {
  timing,
  portalFunding,
  expenses,
  accessoryCost,
  financing,
  possibleDuplicate,
  unexplainedShortfall,
  unexplainedSurplus,
}

/// Compares actual and expected at the same saved count. Current expected is
/// displayed separately, since later movements do not revise that count.
class InventoryReview {
  InventoryReview._(this.variance, this.clues);
  final double? variance;
  final Set<InventoryClue> clues;

  factory InventoryReview.build({
    required Map<String, dynamic>? match,
    required FinanceEngine finance,
    required SmartWorkflow workflow,
  }) {
    if (match == null || match['reset'] == true)
      return InventoryReview._(null, {});
    final date = BaghdadTime.parse(match['measuredAt'] ?? match['at']);
    final actual = confirmedLiquidAssets(readBoxAmounts(match['actual']));
    final expected = confirmedLiquidAssets(
      readBoxAmounts(match['expected'], calculated: true),
    );
    final variance =
        actual == null || expected == null ? null : actual - expected;
    if (date == null) return InventoryReview._(variance, {});

    final clues = <InventoryClue>{};
    final suspects = <(String, Object?, Object?, Object?, String), DateTime>{};
    for (final tx in finance.txs) {
      final wall = tx.wall;
      if (wall == null) continue;
      final kind = workflowKind(tx.raw);
      final (cash, electronic, _) = SmartWorkflow.effect(tx.raw);
      if (wall.isAfter(date)) {
        if (cash != 0 ||
            electronic != 0 ||
            const {
              FinKind.payment,
              FinKind.cashActivation,
              FinKind.archivedDebt,
              FinKind.rebate,
              FinKind.expense,
              FinKind.portalFunding,
            }.contains(tx.kind)) {
          clues.add(InventoryClue.timing);
        }
        continue;
      }
      if (variance == null ||
          variance == 0 ||
          BaghdadTime.monthKey(wall) != BaghdadTime.monthKey(date)) continue;
      if (tx.kind == FinKind.portalFunding)
        clues.add(InventoryClue.portalFunding);
      if (tx.kind == FinKind.expense) clues.add(InventoryClue.expenses);
      if (const {
        WorkKind.ownerFunding,
        WorkKind.personalFunding,
        WorkKind.ownerTopUp,
        WorkKind.personalTopUp,
        WorkKind.refund,
      }.contains(kind)) clues.add(InventoryClue.financing);
      // Similar records are a review prompt only, never an automatic reversal.
      if (tx.kind == FinKind.expense ||
          tx.kind == FinKind.portalFunding ||
          tx.kind == FinKind.payment ||
          tx.kind == FinKind.archivedDebt ||
          kind == WorkKind.itemReceipt) {
        final key = (
          kind?.name ?? tx.kind.name,
          tx.amount,
          tx.raw['fundingAccount'],
          tx.raw['workRef'],
          tx.subject
        );
        final previous = suspects[key];
        if (previous != null &&
            wall.difference(previous).abs() <= const Duration(minutes: 2)) {
          clues.add(InventoryClue.possibleDuplicate);
        }
        suspects[key] = wall;
      }
    }
    if (variance != null && variance != 0) {
      if (workflow.itemCostOutstanding > 0)
        clues.add(InventoryClue.accessoryCost);
      clues.add(variance < 0
          ? InventoryClue.unexplainedShortfall
          : InventoryClue.unexplainedSurplus);
    }
    return InventoryReview._(variance, clues);
  }
}

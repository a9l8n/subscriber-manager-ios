import 'finance_engine.dart';
import 'finance_time.dart';
import 'owner_ledger.dart';

enum BoxAccount {
  cash('النقد'),
  master('الماستركارد'),
  zain('زين كاش'),
  portal('رصيد بوابة FTTH');

  const BoxAccount(this.label);
  final String label;
}

const ownerOpeningKey = 'ownerReconciliationOpening';
const ownerMatchesKey = 'ownerReconciliationHistory';

double? parseReconciliationAmount(String input) {
  var value = input.trim();
  for (var i = 0; i < 10; i++) {
    value = value.replaceAll('٠١٢٣٤٥٦٧٨٩'[i], '$i')
        .replaceAll('۰۱۲۳۴۵۶۷۸۹'[i], '$i');
  }
  value = value.replaceAll('٬', ',').replaceAll('٫', '.');
  if (!RegExp(r'^(?:\d+|\d{1,3}(?:,\d{3})+)(?:\.\d{1,3})?$').hasMatch(value)) {
    return null;
  }
  final parsed = double.tryParse(value.replaceAll(',', ''));
  return parsed != null && parsed.isFinite ? parsed : null;
}

Map<BoxAccount, double> readBoxAmounts(Object? raw) => {
  if (raw is Map)
    for (final account in BoxAccount.values)
      if (raw[account.name] case final num value when value.isFinite && value >= 0)
        account: value.toDouble(),
};

Map<BoxAccount, double> expectedBoxAmounts({
  required DateTime from,
  required Map<BoxAccount, double> openings,
  required Iterable<Map<String, dynamic>> ownerEntries,
  required Iterable<FinTx> transactions,
}) {
  final ledger = OwnerLedger.summarize(ownerEntries.where((entry) {
    final date = BaghdadTime.parse(entry['date'] ?? entry['createdAt']);
    return date != null && !date.isBefore(from) &&
        !OwnerLedger.openingKinds.contains(ownerKindOf(entry['kind']));
  }));
  final amounts = Map<BoxAccount, double>.of(openings);
  void apply(BoxAccount account, double delta) {
    if (amounts.containsKey(account)) {
      amounts[account] = amounts[account]! + delta;
    }
  }
  apply(BoxAccount.cash, ledger.cashDelta);
  apply(BoxAccount.master, ledger.cardDelta);
  apply(BoxAccount.zain, ledger.zainCashDelta);
  var unknownLiquid = false;
  for (final tx in transactions) {
    if (tx.kind == FinKind.activationCost) {
      apply(BoxAccount.portal, -tx.amount);
      continue;
    }
    final isFunding = tx.kind == FinKind.portalFunding;
    final incoming = {FinKind.payment, FinKind.cashActivation,
      FinKind.archivedDebt, FinKind.rebate}.contains(tx.kind);
    if (!isFunding && !incoming && tx.kind != FinKind.expense) continue;
    if (isFunding) apply(BoxAccount.portal, tx.amount);
    final account = switch (tx.raw['fundingAccount']) {
      'cash' => BoxAccount.cash,
      'card' => BoxAccount.master,
      'zainCash' => BoxAccount.zain,
      _ => null,
    };
    if (account == null) {
      unknownLiquid = true;
    } else {
      apply(account, incoming ? tx.amount : -tx.amount);
    }
  }
  if (unknownLiquid) amounts.removeWhere((account, _) => account != BoxAccount.portal);
  return amounts;
}

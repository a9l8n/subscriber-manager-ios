import 'finance_values.dart';
import 'finance_engine.dart';
import 'smart_workflow.dart';
import 'finance_time.dart';
import 'owner_ledger.dart';

enum BoxAccount {
  cash('النقد الموجود بالصندوق'),
  master('الماستركارد'),
  zain('زين كاش'),
  electronic('الرصيد الإلكتروني المتبقي'),
  portal('رصيد بوابة FTTH');

  const BoxAccount(this.label);
  final String label;
}

const visibleBoxAccounts = [
  BoxAccount.cash,
  BoxAccount.electronic,
  BoxAccount.portal
];

const ownerOpeningKey = 'ownerReconciliationOpening';
const ownerOpeningHistoryKey = 'ownerReconciliationOpeningHistory';
const ownerMatchesKey = 'ownerReconciliationHistory';

double? parseReconciliationAmount(String input) {
  var value = input.trim();
  for (var i = 0; i < 10; i++) {
    value = value
        .replaceAll('٠١٢٣٤٥٦٧٨٩'[i], '$i')
        .replaceAll('۰۱۲۳۴۵۶۷۸۹'[i], '$i');
  }
  value = value.replaceAll('٬', ',').replaceAll('٫', '.');
  if (!RegExp(r'^(?:\d+|\d{1,3}(?:,\d{3})+)(?:\.\d{1,3})?$').hasMatch(value)) {
    return null;
  }
  final parsed = double.tryParse(value.replaceAll(',', ''));
  return parsed != null && parsed.isFinite ? parsed : null;
}

Map<BoxAccount, double> readBoxAmounts(Object? raw, {bool calculated = false}) {
  final amounts = <BoxAccount, double>{
    if (raw is Map)
      for (final account in BoxAccount.values)
        if (readWholeDinars(raw[account.name], signed: calculated) case final int value)
          account: value.toDouble(),
  };
  return withElectronicTotal(amounts);
}

/// Only combine complete balances from the same saved snapshot.
Map<BoxAccount, double> withElectronicTotal(Map<BoxAccount, double> amounts) {
  final master = amounts[BoxAccount.master];
  final zain = amounts[BoxAccount.zain];
  return {
    ...amounts,
    if (!amounts.containsKey(BoxAccount.electronic) &&
        master != null &&
        zain != null)
      BoxAccount.electronic: master + zain,
  };
}

Map<BoxAccount, double> expectedBoxAmounts({
  required DateTime from,
  required Map<BoxAccount, double> openings,
  required Iterable<Map<String, dynamic>> ownerEntries,
  required Iterable<FinTx> transactions,
}) {
  final amounts = withElectronicTotal(openings);
  final startOfDay = BaghdadTime.startOfDay(from);
  final splitDay = from.isAfter(startOfDay);
  final undatedOnStart = <Map<String, dynamic>>[];
  final ledger = OwnerLedger.summarize(ownerEntries.where((entry) {
    final raw = entry['effectiveAt'] ?? entry['date'] ?? entry['createdAt'];
    final date = BaghdadTime.parse(raw);
    if ((entry['voided'] != null && readFinanceFlag(entry['voided']) != false) ||
        date == null ||
        OwnerLedger.openingKinds.contains(ownerKindOf(entry['kind'])))
      return false;
    if (splitDay &&
        BaghdadTime.startOfDay(date) == startOfDay &&
        RegExp(r'^\d{4}-\d{2}-\d{2}$').hasMatch('$raw')) {
      undatedOnStart.add(entry);
      return false;
    }
    return !date.isBefore(from);
  }));
  for (final entry in undatedOnStart) {
    final effect = OwnerLedger.summarize([entry]);
    if (effect.cashDelta != 0) amounts.remove(BoxAccount.cash);
    if (effect.cardDelta != 0) amounts.remove(BoxAccount.master);
    if (effect.zainCashDelta != 0) amounts.remove(BoxAccount.zain);
    if (effect.cardDelta + effect.zainCashDelta + effect.electronicDelta != 0) {
      amounts.remove(BoxAccount.electronic);
    }
  }
  void apply(BoxAccount account, double delta) {
    if (amounts.containsKey(account)) {
      amounts[account] = amounts[account]! + delta;
    }
  }

  apply(BoxAccount.cash, ledger.cashDelta);
  apply(BoxAccount.master, ledger.cardDelta);
  apply(BoxAccount.zain, ledger.zainCashDelta);
  apply(BoxAccount.electronic,
      ledger.cardDelta + ledger.zainCashDelta + ledger.electronicDelta);
  var unknownLiquid = false;
  for (final tx in transactions) {
    if (workflowKind(tx.raw) != null) {
      final (cash, electronic, portal) = SmartWorkflow.effect(tx.raw);
      apply(BoxAccount.cash, cash.toDouble());
      apply(BoxAccount.electronic, electronic.toDouble());
      apply(BoxAccount.portal, portal.toDouble());
      continue;
    }
    if (tx.kind == FinKind.activationCost) {
      apply(BoxAccount.portal, -tx.amount);
      continue;
    }
    final isFunding = tx.kind == FinKind.portalFunding;
    final incoming = {
      FinKind.payment,
      FinKind.cashActivation,
      FinKind.archivedDebt,
      FinKind.rebate
    }.contains(tx.kind);
    if (!isFunding && !incoming && tx.kind != FinKind.expense) continue;
    if (isFunding) apply(BoxAccount.portal, tx.amount);
    final account = switch (tx.raw['fundingAccount']) {
      'cash' => BoxAccount.cash,
      'card' => BoxAccount.master,
      'zainCash' => BoxAccount.zain,
      'electronic' => BoxAccount.electronic,
      _ => null,
    };
    if (account == null) {
      unknownLiquid = true;
    } else {
      final delta = incoming ? tx.amount : -tx.amount;
      apply(account, delta);
      if (account == BoxAccount.master || account == BoxAccount.zain) {
        apply(BoxAccount.electronic, delta);
      }
    }
  }
  if (unknownLiquid)
    amounts.removeWhere((account, _) => account != BoxAccount.portal);
  return amounts;
}

double? confirmedLiquidAssets(Map<BoxAccount, double> actual) {
  final cash = actual[BoxAccount.cash];
  final electronic = actual[BoxAccount.electronic];
  return cash == null || electronic == null ? null : cash + electronic;
}

double? confirmedAssets(
    Map<BoxAccount, double> actual, double outstandingDebt) {
  final liquid = confirmedLiquidAssets(actual);
  final portal = actual[BoxAccount.portal];
  return liquid == null || portal == null
      ? null
      : liquid + portal + outstandingDebt;
}

/// A partial comparison when cash and portal are measured but electronic is unknown.
double? assetsBeforeElectronicBalance(
    Map<BoxAccount, double> actual, double outstandingDebt) {
  final cash = actual[BoxAccount.cash];
  final portal = actual[BoxAccount.portal];
  return cash == null ||
          portal == null ||
          actual.containsKey(BoxAccount.electronic)
      ? null
      : cash + portal + outstandingDebt;
}

const ownerCycleKey = 'ownerCurrentFinanceCycle';
const financeResetHistoryKey = 'ownerFinanceResetHistory';

Map<String, int>? readFinanceSnapshot(Object? raw) {
  if (raw is! Map) return null;
  final debt = readWholeDinars(raw['debt']);
  final archived = readWholeDinars(raw['archivedDebt']);
  final owner = readWholeDinars(raw['ownerDue'], signed: true);
  if (debt == null || archived == null || archived > debt || owner == null) {
    return null;
  }
  return {'debt': debt, 'archivedDebt': archived, 'ownerDue': owner};
}

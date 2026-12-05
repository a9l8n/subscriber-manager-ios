import 'package:flutter_test/flutter_test.dart';
import 'package:wakeel_app/services/finance/finance_engine.dart';
import 'package:wakeel_app/services/finance/owner_reconciliation.dart';
import 'package:wakeel_app/services/finance/smart_workflow.dart';
import 'package:wakeel_app/services/messaging/operation_delivery.dart';

Map<String, dynamic> work(
  WorkKind kind,
  int amount, {
  String? id,
  String ref = '',
  int? price,
  String account = 'cash',
}) =>
    {
      'id': id ?? kind.name,
      'opId': id ?? kind.name,
      'type': kind.transactionType,
      'workKind': kind.name,
      'createdAt': '2026-12-01T09:00:00Z',
      'workMonth': '2026-12',
      'amount': amount,
      'workRef': ref,
      'salePrice': price,
      'itemName': 'راوتر',
      'fundingAccount': account,
    };

void main() {
  test('monthly cuts are accrued once and paid amounts settle the entitlement',
      () {
    final rows = [
      work(WorkKind.rebate, 832000),
      work(WorkKind.planSalary, 400000),
      work(WorkKind.planRent, 215000),
      work(WorkKind.planPower, 50000),
      work(WorkKind.salary, 400000),
      work(WorkKind.rent, 215000),
      work(WorkKind.power, 50000),
    ];
    final data = SmartWorkflow(rows);
    expect(data.months['2026-12']!.deductions, 665000);
    expect(data.ownerRebateDue, 167000);
    expect(data.personalDue, 0);
    expect(
        rows
            .map(SmartWorkflow.effect)
            .fold(0, (sum, deltas) => sum + deltas.$1),
        167000);
  });

  test('all funding methods add the same portal balance once', () {
    final cash = work(WorkKind.topUp, 30000);
    final owner = work(WorkKind.ownerTopUp, 40000);
    final personal = work(WorkKind.personalTopUp, 50000);
    final data =
        SmartWorkflow([cash, owner, personal, work(WorkKind.refund, 10000)]);
    expect(SmartWorkflow.effect(cash), (-30000, 0, 30000));
    expect(SmartWorkflow.effect(owner), (0, 0, 40000));
    expect(SmartWorkflow.effect(personal), (0, 0, 50000));
    expect(data.ownerCapitalDelta, 40000);
    expect(data.personalRecoverable, 40000);
    expect(SmartWorkflow.effect(work(WorkKind.cashToElectronic, 20000)),
        (-20000, 20000, 0));
  });

  test('accessory receipts recover cost first and profit is only personal', () {
    final buy = work(WorkKind.itemBuy, 30000, id: 'router', price: 40000);
    final first = work(WorkKind.itemReceipt, 25000, id: 'first', ref: 'router');
    final last = work(WorkKind.itemReceipt, 15000, id: 'last', ref: 'router');
    expect(SmartWorkflow([buy, first]).profitReceived, 0);
    expect(SmartWorkflow([buy, first]).itemCostOutstanding, 5000);
    final result =
        SmartWorkflow([buy, first, last, work(WorkKind.profit, 7000)]);
    expect(result.profitReceived, 10000);
    expect(result.personalDue, 3000);
    expect(result.ownerRebateDue, 0);
    expect(result.itemDebt, 0);
    expect(() => SmartWorkflow([buy, first, work(WorkKind.profit, 1)]),
        throwsStateError);
    expect(
        () => SmartWorkflow(
            [buy, last, work(WorkKind.reversal, 0, ref: 'router')]),
        throwsStateError);
  });

  test('reversal retains source rows and excludes their financial effect', () {
    final expense = work(WorkKind.expense, 10000, id: 'one');
    final rows = [
      expense,
      work(WorkKind.reversal, 0, ref: 'one'),
      work(WorkKind.topUp, 500, account: 'electronic'),
    ];
    final engine = FinanceEngine.build(transactions: rows, history: []);
    expect(rows, contains(expense));
    expect(engine.txs.any((entry) => entry.rawId == 'one'), isFalse);
    expect(engine.txs.last.fundingAccount, FinanceAccount.electronic);
  });

  test('a split owner payout lowers the two liabilities from one movement', () {
    final split = work(WorkKind.ownerSplit, 100000)..['capitalPart'] = 35000;
    final data = SmartWorkflow([
      work(WorkKind.ownerFunding, 80000),
      work(WorkKind.rebate, 832000),
      work(WorkKind.planSalary, 400000),
      work(WorkKind.planRent, 215000),
      work(WorkKind.planPower, 50000),
      split,
    ]);
    expect(data.ownerCapitalDelta, 45000);
    expect(data.ownerRebateDue, 102000);
    expect(SmartWorkflow.effect(split), (-100000, 0, 0));
  });

  test('archived receipts use one route even when Gateway queues review', () {
    expect(archivedReceiptOpensPhone({}, gatewayOwnsArchive: true), isFalse);
    expect(archivedReceiptOpensPhone({}, gatewayOwnsArchive: false), isTrue);
    expect(
        archivedReceiptOpensPhone({'mobileManualMessaging': true},
            gatewayOwnsArchive: true),
        isTrue);
    expect(
        archivedReceiptOpensPhone({'mobileManualMessaging': false},
            gatewayOwnsArchive: false),
        isFalse);
    expect(
        archivedReceiptOpensPhone({}, gatewayOwnsArchive: false, stopped: true),
        isFalse);
  });

  test('unknown balances remain unknown', () {
    expect(confirmedLiquidAssets({BoxAccount.cash: 50}), isNull);
    expect(SmartWorkflow(const []).months, isEmpty);
  });
}

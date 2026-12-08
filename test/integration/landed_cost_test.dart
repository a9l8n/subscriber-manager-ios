// سياسة النقل المعتمدة: التكلفة تدخل البضاعة مرة واحدة، والصندوق يتأثر بما
// دُفع منه فعلاً فقط، وفرق مرتجع الشراء في حساب مستقل.
@Tags(['integration'])
library;

import 'package:flutter_test/flutter_test.dart';
import 'package:wakeel_app/data/inventory/inventory_invoice_service.dart';
import 'package:wakeel_app/data/inventory/inventory_service.dart';
import 'package:wakeel_app/data/operations/financial_workflow_service.dart';
import 'package:wakeel_app/services/finance/finance_engine.dart';
import 'package:wakeel_app/services/finance/finance_time.dart';
import 'package:wakeel_app/services/finance/owner_ledger.dart';

import '../support/relational_env.dart';

void main() {
  late RelationalEnv env;
  late InventoryService inventory;
  late InventoryInvoiceService invoices;
  var sequence = 0;

  setUp(() async {
    env = RelationalEnv();
    await env.setUp();
    inventory = InventoryService(db: env.db);
    invoices = InventoryInvoiceService(db: env.db);
    for (final id in ['A', 'B']) {
      await inventory.createProduct(id: id, name: 'صنف $id');
    }
  });

  tearDown(() => env.tearDown());

  String op() => 'op-landed-${++sequence}';

  // A بقيمة 3000 (كمية 1) وB بقيمة 1000 (كمية 4).
  Future<InvoiceOutcome> buy({
    String? mode,
    List<InvoiceChargeInput> charges = const [],
    String allocation = 'value',
    double transport = 0,
    String? opId,
    double? weightA,
    double? weightB,
    double? shareA,
    double? shareB,
    String account = 'cash',
  }) =>
      invoices.createPurchaseInvoice(
        opId: opId ?? op(),
        transportMode: mode,
        charges: charges,
        allocation: allocation,
        transport: transport,
        account: account,
        lines: [
          InvoiceLineInput(
              productId: 'A',
              quantity: 1,
              unitPrice: 3000,
              weight: weightA,
              chargeShare: shareA),
          InvoiceLineInput(
              productId: 'B',
              quantity: 4,
              unitPrice: 250,
              weight: weightB,
              chargeShare: shareB),
        ],
      );

  Future<double> costOf(String id) async {
    final stock = await inventory.stockOf(id);
    return stock.avgCost * stock.quantity;
  }

  Future<FinSummary> summary() async {
    final rows = await env.db.query('transactions');
    return FinanceEngine.build(
      transactions: [
        for (final row in rows)
          {
            'id': row['id'],
            'opId': row['op_id'],
            'type': row['raw_type'],
            'amount': row['amount'],
            'createdAt': row['occurred_at_utc'],
            'fundingAccount': row['funding_account'],
            'category': row['category'],
          }
      ],
      history: const [],
    ).summarize(FinRange.all);
  }

  Future<OwnerSummary> owner() async => OwnerLedger.summarize([
        for (final row in await env.db.query('owner_entries'))
          {'kind': row['kind'], 'amount': row['amount']}
      ]);

  Future<int> rows(String table) async => (await env.db.query(table)).length;

  const carrier =
      InvoiceChargeInput(kind: 'external_carrier', amount: 400, payee: 'ناقل');

  test('ناقل خارجي نقداً: يدخل التكلفة ويخصم الصندوق مرة، ولا يُضاف للمورد',
      () async {
    final result = await buy(mode: 'external', charges: [carrier]);
    final invoice = await invoices.invoice(result.invoiceId);

    expect(invoice['total_micro'], 4000000000);
    expect(invoice['charges_micro'], 400000000);
    expect(invoice['cost_micro'], 4400000000);
    expect(await costOf('A'), closeTo(3300, 0.001));
    expect(await costOf('B'), closeTo(1100, 0.001));
    final s = await summary();
    expect(s.cashBoxFlow, closeTo(-4400, 0.001));
    expect((await invoices.tradeSummary()).cashOut, 4400000000);
  });

  test('ناقل آجل: التزام بلا حركة صندوق، وتسديده لا يعيد تقييم البضاعة',
      () async {
    final result = await buy(mode: 'external', charges: const [
      InvoiceChargeInput(
          kind: 'external_carrier', amount: 400, payment: 'credit'),
    ]);
    expect((await summary()).cashBoxFlow, closeTo(-4000, 0.001));
    expect((await invoices.tradeSummary()).chargesPayable, 400000000);
    final before = await costOf('A');

    final charge = (await invoices.invoiceCharges(result.invoiceId)).single;
    final payOp = op();
    await invoices.payCharge(
        opId: payOp, chargeId: '${charge['id']}', amount: 150);
    await invoices.payCharge(
        opId: payOp, chargeId: '${charge['id']}', amount: 150);

    expect((await invoices.tradeSummary()).chargesPayable, 250000000);
    expect((await summary()).cashBoxFlow, closeTo(-4150, 0.001));
    expect(await costOf('A'), before);
    await expectLater(
        invoices.payCharge(
            opId: op(), chargeId: '${charge['id']}', amount: 251),
        throwsStateError);
  });

  test('سيارة المالك: ما دفعه المالك يزيد مستحقه ولا يخصم الصندوق', () async {
    await buy(mode: 'owner_car', charges: const [
      InvoiceChargeInput(kind: 'owner_car', amount: 100),
      InvoiceChargeInput(kind: 'owner_car', amount: 300, payment: 'owner'),
    ]);

    expect((await summary()).cashBoxFlow, closeTo(-4100, 0.001));
    final due = await owner();
    expect(due.totalDue, 300);
    expect(due.cashDelta, 0);
    expect(await costOf('A') + await costOf('B'), closeTo(4400, 0.001));
  });

  test('ما دفعه المالك لا يُحتسب مرتين: لا تسديد لاحق، والتسوية تخصم الصندوق مرة',
      () async {
    final result = await buy(mode: 'owner_car', charges: const [
      InvoiceChargeInput(kind: 'owner_car', amount: 300, payment: 'owner'),
    ]);
    final charge = (await invoices.invoiceCharges(result.invoiceId)).single;
    await expectLater(
        invoices.payCharge(
            opId: op(), chargeId: '${charge['id']}', amount: 300),
        throwsStateError);
    expect(await rows('owner_entries'), 1);
    expect((await owner()).totalDue, 300);

    final workflow = FinancialWorkflowService(db: env.db);
    final settle = op();
    await workflow.settleOwner(opId: settle, full: true);
    await workflow.settleOwner(opId: settle, full: true);
    final after = await owner();
    expect(after.totalDue, 0);
    expect(after.cashDelta, -300);
  });

  test('مصروف المالك اليدوي يلزمه مرجع، ولا يتكرر بالمرجع نفسه', () async {
    final workflow = FinancialWorkflowService(db: env.db);
    Future<void> record(String note) async {
      await workflow.recordOwnerEntry(
          opId: op(),
          kind: 'paidOnBehalf',
          amount: 50000,
          date: '2026-01-10',
          note: note);
    }

    await expectLater(record(''), throwsStateError);
    await record('وصل 12');
    await expectLater(record('وصل 12'), throwsStateError);
    await record('وصل 13');
    final due = await owner();
    expect(due.totalDue, 100000);
    expect(due.cashDelta, 0);
  });

  test('النقل ضمن السعر: لا تكلفة ولا خصم إضافي، وأي إضافة تُرفض', () async {
    await buy(mode: 'included');
    expect(await costOf('A'), closeTo(3000, 0.001));
    expect((await summary()).cashBoxFlow, closeTo(-4000, 0.001));
    await expectLater(
        buy(mode: 'included', charges: [carrier]), throwsArgumentError);
    await expectLater(
        buy(mode: 'external', charges: [carrier], transport: 50),
        throwsArgumentError);
    await expectLater(buy(mode: 'external'), throwsArgumentError);
    await expectLater(
        buy(mode: 'owner_car', charges: const [
          InvoiceChargeInput(
              kind: 'owner_car', amount: 10, payment: 'credit'),
        ]),
        throwsArgumentError);
    expect(await rows('inv_invoices'), 1);
  });

  test('التوزيع بالكمية والوزن واليدوي، والمجموع مطابق للميكرو', () async {
    Future<List<int>> shares(InvoiceOutcome result) async => [
          for (final item in await invoices.invoiceItems(result.invoiceId))
            item['charge_micro'] as int
        ];

    expect(
        await shares(await buy(
            mode: 'external', charges: [carrier], allocation: 'quantity')),
        [80000000, 320000000]);
    expect(
        await shares(await buy(
            mode: 'external',
            charges: [carrier],
            allocation: 'weight',
            weightA: 3,
            weightB: 1)),
        [300000000, 100000000]);
    expect(
        await shares(await buy(
            mode: 'external',
            charges: [carrier],
            allocation: 'manual',
            shareA: 400,
            shareB: 0)),
        [400000000, 0]);
    final uneven = await shares(await buy(
        mode: 'external',
        charges: const [
          InvoiceChargeInput(kind: 'external_carrier', amount: 100)
        ],
        allocation: 'weight',
        weightA: 1,
        weightB: 2));
    expect(uneven.fold<int>(0, (a, b) => a + b), 100000000);

    await expectLater(
        buy(mode: 'external', charges: [carrier], allocation: 'weight'),
        throwsArgumentError);
    await expectLater(
        buy(
            mode: 'external',
            charges: [carrier],
            allocation: 'manual',
            shareA: 1,
            shareB: 1),
        throwsA(anything));
  });

  test('إعادة نفس العملية لا تكرر التكلفة ولا حركتها', () async {
    final id = op();
    await buy(opId: id, mode: 'external', charges: [carrier]);
    await buy(opId: id, mode: 'external', charges: [carrier]);
    expect(await rows('inv_invoice_charges'), 1);
    expect(await rows('inv_charge_payments'), 1);
    expect((await summary()).cashBoxFlow, closeTo(-4400, 0.001));
  });

  test('الدفع بالماستر لا يغيّر الصندوق النقدي', () async {
    await buy(account: 'card');
    final s = await summary();
    expect(s.cashBoxFlow, 0);
    expect(s.tradeCashNet, closeTo(-4000, 0.001));
  });

  test('مرتجع الشراء يخرج بالتكلفة الدفترية ويسجل الفرق مستقلاً', () async {
    await invoices.createPurchaseInvoice(opId: op(), lines: const [
      InvoiceLineInput(productId: 'A', quantity: 10, unitPrice: 100),
    ]);
    final second = await invoices.createPurchaseInvoice(
        opId: op(),
        lines: const [
          InvoiceLineInput(productId: 'A', quantity: 10, unitPrice: 200),
        ]);
    final sold = await invoices.createSaleInvoice(opId: op(), lines: const [
      InvoiceLineInput(productId: 'A', quantity: 5, unitPrice: 300),
    ]);
    final profit = (await invoices.invoice(sold.invoiceId))['profit_micro'];

    final item = (await invoices.invoiceItems(second.invoiceId)).single;
    await invoices.returnInvoiceItems(
        opId: op(),
        invoiceId: second.invoiceId,
        lines: [
          ReturnLineInput(invoiceItemId: item['id'] as int, quantity: 4)
        ]);

    // المتوسط 150: خرج 600، والمسترد 800 → فرق +200.
    final stock = await inventory.stockOf('A');
    expect(stock.quantity, 11);
    expect(stock.avgCost, closeTo(150, 0.001));
    final ret = (await env.db.query('inv_invoice_returns')).single;
    expect(ret['total_micro'], 800000000);
    expect(ret['cost_micro'], 600000000);
    expect(ret['variance_micro'], 200000000);
    expect((await invoices.tradeSummary()).returnVariance, 200000000);
    expect((await invoices.invoice(sold.invoiceId))['profit_micro'], profit);
  });
}

@Tags(['integration'])
library;

// اختبارات تراجع لعيوب مالية/مخزنية كُشفت بمراجعة أعمال CS4/CS6.
import 'package:flutter_test/flutter_test.dart';
import 'package:wakeel_app/data/inventory/inventory_invoice_service.dart';
import 'package:wakeel_app/data/inventory/inventory_service.dart';
import 'package:wakeel_app/data/operations/external_activation_service.dart';
import 'package:wakeel_app/data/operations/financial_operation_service.dart';
import 'package:wakeel_app/data/operations/financial_workflow_service.dart';

import '../support/relational_env.dart';

void main() {
  late RelationalEnv env;
  late InventoryService inventory;
  late InventoryInvoiceService invoices;
  late FinancialWorkflowService workflow;
  late ExternalActivationService external;
  late DateTime now;
  var seq = 0;

  setUp(() async {
    env = RelationalEnv();
    await env.setUp();
    now = DateTime.utc(2026, 3, 1, 9);
    inventory = InventoryService(db: env.db, now: () => now);
    invoices = InventoryInvoiceService(db: env.db, now: () => now);
    workflow = FinancialWorkflowService(db: env.db, now: () => now);
    external = ExternalActivationService(db: env.db, now: () => now);
    await env.db.insert('subscribers', {
      'id': 'C1',
      'portal_subscription_id': 'S1',
      'username': 'sub1',
      'name': 'مشترك',
      'raw_json': '{}',
    });
    await env.db.insert('portal_subscriptions', {
      'subscription_id': 'S1',
      'username': 'sub1',
      'status': 'Active',
      'expires_at': '2026-03-05T00:00:00.000Z',
      'raw_json': '{}',
      'synced_at': now.toIso8601String(),
    });
  });

  tearDown(() => env.tearDown());

  String op() => 'op_review_${++seq}';

  Future<int> count(String table) async {
    final rows = await env.db.rawQuery('SELECT COUNT(*) AS n FROM $table');
    return (rows.first['n'] as num).toInt();
  }

  Future<void> product(String id, {bool serials = false}) => inventory
      .createProduct(id: id, name: 'منتج $id', trackSerials: serials);

  Future<InvoiceOutcome> buy(List<InvoiceLineInput> lines) =>
      invoices.createPurchaseInvoice(opId: op(), lines: lines);

  Future<InvoiceOutcome> sell(List<InvoiceLineInput> lines,
          {String paymentType = 'cash'}) =>
      invoices.createSaleInvoice(
          opId: op(), paymentType: paymentType, lines: lines);

  test('عكس الحركة نفسها مرتين مرفوض ولا يضاعف الدين', () async {
    await workflow.recordPayment(opId: op(), subscriberId: 'C1', amount: 25000);
    final payment = (await env.db.query('transactions')).single;
    final target = '${payment['row_uid']}';
    final first = await workflow.reverseOperation(
        opId: op(), targetRowUid: target, reason: 'خطأ إدخال');
    expect(first.state, OperationState.committed);
    final rows = await count('transactions');

    final second = await workflow
        .reverseOperation(
            opId: op(), targetRowUid: target, reason: 'ضغطة ثانية')
        .then<Object?>((o) => o.state, onError: (Object e) => e);
    expect(second, isNot(OperationState.committed));
    expect(await count('transactions'), rows, reason: 'لا قيد تعويضي ثانٍ');
  });

  test('سطرا مرتجع لنفس الصنف لا يتجاوزان الكمية المبيعة', () async {
    await product('P1');
    await product('P2');
    await buy(const [
      InvoiceLineInput(productId: 'P1', quantity: 10, unitPrice: 1000),
      InvoiceLineInput(productId: 'P2', quantity: 10, unitPrice: 1000),
    ]);
    final sold = await sell(const [
      InvoiceLineInput(productId: 'P1', quantity: 2, unitPrice: 1500),
      InvoiceLineInput(productId: 'P2', quantity: 2, unitPrice: 5000),
    ]);
    final item = (await invoices.invoiceItems(sold.invoiceId)).first;
    final itemId = (item['id'] as num).toInt();
    await expectLater(
      invoices.returnInvoiceItems(
          opId: op(),
          invoiceId: sold.invoiceId,
          lines: [
            ReturnLineInput(invoiceItemId: itemId, quantity: 2),
            ReturnLineInput(invoiceItemId: itemId, quantity: 2),
          ]).then((o) => o.committed ? o : throw StateError('rejected')),
      throwsA(anything),
    );
    expect((await inventory.stockOf('P1')).quantity, 8);
    expect(await count('inv_invoice_returns'), 0);
  });

  test('نقد التجارة بالميكرو الدقيق مثل بقية الملخص', () async {
    await product('P1');
    await buy(const [
      InvoiceLineInput(productId: 'P1', quantity: 2, unitPrice: 1000.5),
    ]);
    await sell(const [
      InvoiceLineInput(productId: 'P1', quantity: 1, unitPrice: 1500.25),
    ]);
    final summary = await invoices.tradeSummary();
    expect(summary.cashIn, 1500250000);
    expect(summary.cashOut, 2001000000);
    expect(summary.cashNet, -500750000);
  });

  test('مرتجع البيع يخفض التكلفة مع الإيراد فيبقى الملخص متسقاً', () async {
    await product('P1');
    await buy(const [
      InvoiceLineInput(productId: 'P1', quantity: 4, unitPrice: 1000),
    ]);
    final sold = await sell(const [
      InvoiceLineInput(productId: 'P1', quantity: 4, unitPrice: 1500),
    ]);
    final item = (await invoices.invoiceItems(sold.invoiceId)).single;
    await invoices.returnInvoiceItems(
        opId: op(),
        invoiceId: sold.invoiceId,
        lines: [
          ReturnLineInput(
              invoiceItemId: (item['id'] as num).toInt(), quantity: 1),
        ]);
    final summary = await invoices.tradeSummary();
    expect(summary.salesTotal, 4500000000);
    expect(summary.salesCost, 3000000000);
    expect(summary.salesProfit, summary.salesTotal - summary.salesCost);
  });

  // السياسة المعتمدة (V6): الإخراج بالتكلفة الدفترية والفرق في حساب مستقل،
  // فلا تبقى قيمة بلا كمية ولا قيمة سالبة.
  test('مرتجع شراء أغلى من المتوسط لا يترك قيمة بلا كمية أو سالبة', () async {
    await product('P1');
    await buy(const [
      InvoiceLineInput(productId: 'P1', quantity: 1, unitPrice: 10),
    ]);
    final expensive = await buy(const [
      InvoiceLineInput(productId: 'P1', quantity: 1, unitPrice: 1000),
    ]);
    await sell(const [
      InvoiceLineInput(productId: 'P1', quantity: 1, unitPrice: 2000),
    ]);
    final item = (await invoices.invoiceItems(expensive.invoiceId)).single;
    final result = await invoices.returnInvoiceItems(
        opId: op(),
        invoiceId: expensive.invoiceId,
        lines: [
          ReturnLineInput(
              invoiceItemId: (item['id'] as num).toInt(), quantity: 1),
        ]);
    expect(result.committed, isTrue);
    final ret = (await env.db.query('inv_invoice_returns')).single;
    expect(ret['variance_micro'],
        (ret['total_micro'] as int) - (ret['cost_micro'] as int));
    expect(ret['variance_micro'] as int, greaterThan(0));
    final stock = (await env.db
            .query('inv_stock', where: 'product_id = ?', whereArgs: ['P1']))
        .single;
    expect(stock['quantity'], 0);
    expect(stock['total_cost_micro'], 0);
  });

  test('الجرد والمرتجع الكمي مرفوضان لمنتج مسلسل', () async {
    await product('P1', serials: true);
    await buy(const [
      InvoiceLineInput(
          productId: 'P1', unitPrice: 5000, serials: [SerialInput('SN1')]),
    ]);
    await expectLater(
        inventory.countAdjustment(
            productId: 'P1', countedQuantity: 5, source: 'count'),
        throwsStateError);
    await expectLater(
        inventory.returnQuantity(
            productId: 'P1',
            quantity: 1,
            originalUnitCost: 1,
            source: 'manual'),
        throwsStateError);
    expect((await inventory.stockOf('P1')).quantity, 1);
  });

  test('مطالبة الضمان: فاتورة تحوي الوحدة ومطالبة مفتوحة واحدة', () async {
    await product('P1', serials: true);
    await buy(const [
      InvoiceLineInput(
          productId: 'P1',
          unitPrice: 5000,
          serials: [SerialInput('SN1'), SerialInput('SN2')]),
    ]);
    final sold = await sell(const [
      InvoiceLineInput(
          productId: 'P1', unitPrice: 7000, serials: [SerialInput('SN1')]),
    ]);
    await expectLater(
        invoices.openWarrantyClaim(
            id: 'W1', serial: 'SN2', invoiceId: sold.invoiceId),
        throwsStateError);
    final ok = await invoices.openWarrantyClaim(
        id: 'W2', serial: 'SN1', invoiceId: sold.invoiceId);
    expect(ok['status'], 'open');
    await expectLater(invoices.openWarrantyClaim(id: 'W3', serial: 'SN1'),
        throwsStateError);
  });

  Future<void> setExpiry(String value) => env.db.update(
      'portal_subscriptions', {'expires_at': value},
      where: 'subscription_id = ?', whereArgs: ['S1']);

  test('التفعيل المسجّل من MILANO لا يظهر تفعيلاً خارجياً', () async {
    await external.detectFromPortal();
    await workflow.recordActivation(
        opId: op(),
        subscriptionId: 'S1',
        amount: 35000,
        paid: false,
        chargeNote: 'تفعيل من التطبيق');
    now = now.add(const Duration(minutes: 5));
    await setExpiry('2026-04-05T00:00:00.000Z');
    expect(await external.detectFromPortal(), isEmpty);
  });

  test('تأكيد «مقبوض» بمبلغ صفر مرفوض', () async {
    await external.detectFromPortal();
    await setExpiry('2026-03-06T00:00:00.000Z');
    final row = (await external.detectFromPortal()).single;
    await expectLater(
        external.confirm(
            id: '${row['id']}',
            opId: op(),
            decision: ExternalActivationDecision.paid,
            expectedRevision: 0),
        throwsArgumentError);
    expect(await count('transactions'), 0);
  });
}

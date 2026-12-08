@Tags(['integration'])
library;

import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:wakeel_app/data/inventory/inventory_invoice_service.dart';
import 'package:wakeel_app/data/inventory/inventory_service.dart';
import 'package:wakeel_app/services/finance/finance_engine.dart';
import 'package:wakeel_app/services/finance/finance_time.dart';

import '../support/relational_env.dart';

void main() {
  late RelationalEnv env;
  late InventoryService inventory;
  late InventoryInvoiceService invoices;
  late DateTime now;
  var opSeq = 0;

  setUp(() async {
    env = RelationalEnv();
    await env.setUp();
    now = DateTime.utc(2026, 2, 1, 10);
    inventory = InventoryService(db: env.db, now: () => now);
    invoices = InventoryInvoiceService(db: env.db, now: () => now);
  });

  tearDown(() => env.tearDown());

  String op() => 'op_test_${++opSeq}';

  Future<void> product(String id,
          {bool serials = false, int warrantyDays = 0}) async {
    await inventory.createProduct(
        id: id, name: 'منتج $id', trackSerials: serials);
    if (warrantyDays > 0) {
      await env.db.update('inv_products', {'warranty_days': warrantyDays},
          where: 'id = ?', whereArgs: [id]);
    }
  }

  Future<InvoiceOutcome> purchase({
    required List<InvoiceLineInput> lines,
    String paymentType = 'cash',
    double paid = 0,
    double discount = 0,
    double transport = 0,
    String? opId,
  }) =>
      invoices.createPurchaseInvoice(
        opId: opId ?? op(),
        paymentType: paymentType,
        paidAmount: paid,
        discount: discount,
        transport: transport,
        lines: lines,
      );

  Future<InvoiceOutcome> sale({
    required List<InvoiceLineInput> lines,
    String paymentType = 'cash',
    double paid = 0,
    double discount = 0,
    double transport = 0,
    String? opId,
  }) =>
      invoices.createSaleInvoice(
        opId: opId ?? op(),
        paymentType: paymentType,
        paidAmount: paid,
        discount: discount,
        transport: transport,
        lines: lines,
      );

  Future<Map<String, Object?>> invoice(String id) => invoices.invoice(id);

  Future<int> tradeTxCount(String type) async {
    final rows = await env.db.rawQuery(
        'SELECT COUNT(*) AS n FROM transactions WHERE raw_type = ?', [type]);
    return ((rows.first['n'] as num?) ?? 0).toInt();
  }

  group('فاتورة الشراء', () {
    test('نقداً: النقل يدخل التكلفة والخصم يخفضها بلا فقدان ميكرو', () async {
      await product('P1');
      final result = await purchase(lines: [
        const InvoiceLineInput(
            productId: 'P1', quantity: 10, unitPrice: 1000),
      ], discount: 100, transport: 500);
      expect(result.committed, isTrue);
      final row = await invoice(result.invoiceId);
      expect(row['subtotal_micro'], 10000000000);
      expect(row['discount_micro'], 100000000);
      expect(row['transport_micro'], 500000000);
      expect(row['total_micro'], 10400000000);
      expect(row['paid_micro'], 10400000000);
      expect(row['due_micro'], 0);

      final stock = await inventory.stockOf('P1');
      expect(stock.quantity, 10);
      expect(stock.avgCost, 1040);
      expect(await tradeTxCount('trade_purchase'), 1);
    });

    test('آجلاً ثم دفع لاحق، ورفض الدفع الزائد', () async {
      await product('P1');
      final result = await purchase(
        lines: [
          const InvoiceLineInput(
              productId: 'P1', quantity: 5, unitPrice: 1000),
        ],
        paymentType: 'credit',
      );
      var row = await invoice(result.invoiceId);
      expect(row['paid_micro'], 0);
      expect(row['due_micro'], 5000000000);
      expect(await tradeTxCount('trade_purchase'), 0);

      final paid = await invoices.payInvoice(
          opId: op(),
          invoiceId: result.invoiceId,
          amount: 2000);
      expect(paid.committed, isTrue);
      row = await invoice(result.invoiceId);
      expect(row['paid_micro'], 2000000000);
      expect(row['due_micro'], 3000000000);
      expect(await tradeTxCount('trade_payable_payment'), 1);

      await expectLater(
          invoices.payInvoice(
              opId: op(),
              invoiceId: result.invoiceId,
              amount: 4000),
          throwsStateError);
    });

    test('الخصم والنقل يُوزَّعان على الأصناف بمجموع مطابق', () async {
      await product('P1');
      await product('P2');
      final result = await purchase(lines: [
        const InvoiceLineInput(
            productId: 'P1', quantity: 3, unitPrice: 333.333333),
        const InvoiceLineInput(
            productId: 'P2', quantity: 7, unitPrice: 111.111111),
      ], discount: 0.000007, transport: 0.000011);
      final items = await invoices.invoiceItems(result.invoiceId);
      final costSum = items.fold<int>(
          0, (sum, item) => sum + (item['cost_total_micro'] as num).toInt());
      final row = await invoice(result.invoiceId);
      expect(costSum, (row['total_micro'] as num).toInt());
      final netSum = items.fold<int>(
          0, (sum, item) => sum + (item['net_total_micro'] as num).toInt());
      expect(netSum,
          (row['subtotal_micro'] as num).toInt() - (row['discount_micro'] as num).toInt());
    });

    test('مرتجع شراء يخصم المخزون بالتكلفة الأصلية ويخفض الذمة', () async {
      await product('P1');
      final result = await purchase(
        lines: [
          const InvoiceLineInput(
              productId: 'P1', quantity: 5, unitPrice: 1000),
        ],
        paymentType: 'credit',
      );
      await invoices.payInvoice(
          opId: op(), invoiceId: result.invoiceId, amount: 2000);
      final item = (await invoices.invoiceItems(result.invoiceId)).single;
      final returned = await invoices.returnInvoiceItems(
        opId: op(),
        invoiceId: result.invoiceId,
        lines: [
          ReturnLineInput(invoiceItemId: item['id'] as int, quantity: 2)
        ],
      );
      expect(returned.committed, isTrue);
      final row = await invoice(result.invoiceId);
      expect(row['total_micro'], 3000000000);
      expect(row['paid_micro'], 2000000000);
      expect(row['due_micro'], 1000000000);
      expect((await inventory.stockOf('P1')).quantity, 3);
      final ret = await env.db.rawQuery(
          'SELECT refund_micro FROM inv_invoice_returns WHERE invoice_id = ?',
          [result.invoiceId]);
      expect(ret.single['refund_micro'], 0);
    });
  });

  group('فاتورة البيع', () {
    test('ربح التجارة = صافي البيع − التكلفة، منفصل عن الاشتراكات', () async {
      await product('P1');
      await purchase(lines: [
        const InvoiceLineInput(
            productId: 'P1', quantity: 10, unitPrice: 1000),
      ], transport: 500);
      final result = await sale(lines: [
        const InvoiceLineInput(
            productId: 'P1', quantity: 4, unitPrice: 2000),
      ], discount: 200, transport: 100);
      final row = await invoice(result.invoiceId);
      // إجمالي: 8000 − 200 + 100 = 7900؛ التكلفة 4×1050 = 4200؛ الربح 3600.
      expect(row['total_micro'], 7900000000);
      expect(row['cost_micro'], 4200000000);
      expect(row['profit_micro'], 3600000000);
      expect((await inventory.stockOf('P1')).quantity, 6);

      final txs = await env.db.query('transactions');
      final engine = FinanceEngine.build(
        transactions: [
          for (final tx in txs)
            {
              'id': tx['id'],
              'opId': tx['op_id'],
              'type': tx['raw_type'],
              'amount': tx['amount'],
              'createdAt': tx['occurred_at_utc'],
              'fundingAccount': tx['funding_account'],
              'category': tx['category'],
            }
        ],
        history: const [],
      );
      final summary = engine.summarize(FinRange.all);
      expect(summary.payments, 0);
      expect(summary.cashActivations, 0);
      expect(summary.expenses, 0);
      expect(summary.netProfitAccrual, 0,
          reason: 'ربح الاشتراكات لا يتأثر بالتجارة');
      expect(summary.accrualRevenue, 0);
      expect(summary.tradeCashNet, 7900 - 10500);
      expect(summary.cashBoxFlow, summary.tradeCashNet);
    });

    test('الدفع الجزئي ثم التحصيل، ومنع تجاوز المتبقي', () async {
      await product('P1');
      await purchase(lines: [
        const InvoiceLineInput(
            productId: 'P1', quantity: 5, unitPrice: 1000),
      ]);
      final result = await sale(
        lines: [
          const InvoiceLineInput(
              productId: 'P1', quantity: 2, unitPrice: 1500),
        ],
        paymentType: 'partial',
        paid: 1000,
      );
      var row = await invoice(result.invoiceId);
      expect(row['total_micro'], 3000000000);
      expect(row['paid_micro'], 1000000000);
      expect(row['due_micro'], 2000000000);
      await invoices.payInvoice(
          opId: op(), invoiceId: result.invoiceId, amount: 2000);
      row = await invoice(result.invoiceId);
      expect(row['due_micro'], 0);
      await expectLater(
          invoices.payInvoice(
              opId: op(), invoiceId: result.invoiceId, amount: 1),
          throwsStateError);
    });

    test('بيع الوحدة المسلسلة مرة واحدة فقط والضمان يُسجَّل', () async {
      await product('P1', serials: true, warrantyDays: 365);
      await purchase(lines: [
        const InvoiceLineInput(
            productId: 'P1',
            unitPrice: 5000,
            serials: [SerialInput('SN1', mac: 'AA:BB:CC:DD:EE:01')]),
      ]);
      final result = await sale(lines: [
        const InvoiceLineInput(
            productId: 'P1', unitPrice: 7000, serials: [SerialInput('SN1')]),
      ]);
      final row = await invoice(result.invoiceId);
      expect(row['profit_micro'], 2000000000);
      final unit = await inventory.unitBySerial('SN1');
      expect(unit['status'], 'sold');
      expect(unit['warranty_end'], isNotNull);
      await expectLater(
          sale(lines: [
            const InvoiceLineInput(
                productId: 'P1',
                unitPrice: 7000,
                serials: [SerialInput('SN1')]),
          ]),
          throwsStateError);
    });

    test('مرتجع بيع مسلسل يعيد الوحدة ويكون الرد نقدياً بعد تسوية المتبقي',
        () async {
      await product('P1', serials: true);
      await purchase(lines: [
        const InvoiceLineInput(
            productId: 'P1', unitPrice: 5000, serials: [SerialInput('SN1')]),
      ]);
      final result = await sale(lines: [
        const InvoiceLineInput(
            productId: 'P1', unitPrice: 7000, serials: [SerialInput('SN1')]),
      ]);
      final item = (await invoices.invoiceItems(result.invoiceId)).single;
      final returned = await invoices.returnInvoiceItems(
        opId: op(),
        invoiceId: result.invoiceId,
        lines: [ReturnLineInput(invoiceItemId: item['id'] as int, serial: 'SN1')],
      );
      expect(returned.committed, isTrue);
      final row = await invoice(result.invoiceId);
      expect(row['total_micro'], 0);
      expect(row['paid_micro'], 0);
      expect(row['due_micro'], 0);
      expect(row['profit_micro'], 0);
      expect(await tradeTxCount('trade_sale_refund'), 1);
      expect((await inventory.unitBySerial('SN1'))['status'], 'inStock');
      await expectLater(
          invoices.returnInvoiceItems(
            opId: op(),
            invoiceId: result.invoiceId,
            lines: [
              ReturnLineInput(
                  invoiceItemId: item['id'] as int, serial: 'SN1')
            ],
          ),
          throwsStateError);
    });
  });

  group('الذرّية والتكرار والتزامن', () {
    test('إعادة نفس العملية لا تنشئ فاتورة أو حركة مخزون ثانية', () async {
      await product('P1');
      final first = await purchase(
        opId: 'op_same',
        lines: [
          const InvoiceLineInput(
              productId: 'P1', quantity: 2, unitPrice: 1000),
        ],
      );
      final second = await purchase(
        opId: 'op_same',
        lines: [
          const InvoiceLineInput(
              productId: 'P1', quantity: 2, unitPrice: 1000),
        ],
      );
      expect(second.replayed, isTrue);
      expect(second.invoiceId, first.invoiceId);
      final count = await env.db
          .rawQuery('SELECT COUNT(*) AS n FROM inv_invoices');
      expect(count.first['n'], 1);
      expect((await inventory.stockOf('P1')).quantity, 2);
      expect(await tradeTxCount('trade_purchase'), 1);
    });

    test('فشل سطر لاحق يتراجع عن الفاتورة والمخزون والصندوق كاملاً', () async {
      await product('P1', serials: true);
      await purchase(lines: [
        const InvoiceLineInput(
            productId: 'P1',
            unitPrice: 5000,
            serials: [SerialInput('SN1'), SerialInput('SN2')]),
      ]);
      await expectLater(
          sale(opId: 'op_rollback', lines: [
            const InvoiceLineInput(
                productId: 'P1', unitPrice: 7000, serials: [SerialInput('SN1')]),
            const InvoiceLineInput(
                productId: 'P1', unitPrice: 7000, serials: [SerialInput('NOPE')]),
          ]),
          throwsA(anything));
      expect((await inventory.unitBySerial('SN1'))['status'], 'inStock');
      final inv = await env.db
          .rawQuery("SELECT COUNT(*) AS n FROM inv_invoices WHERE id = 'inv_op_rollback'");
      expect(inv.first['n'], 0);
      expect(await tradeTxCount('trade_sale'), 0);
    });

    test('بيعان متزامنان لنفس الجهاز: واحد فقط ينجح', () async {
      await product('P1', serials: true);
      await purchase(lines: [
        const InvoiceLineInput(
            productId: 'P1', unitPrice: 5000, serials: [SerialInput('SN1')]),
      ]);
      final results = await Future.wait([
        sale(lines: [
          const InvoiceLineInput(
              productId: 'P1', unitPrice: 7000, serials: [SerialInput('SN1')]),
        ]).then<Object>((value) => value, onError: (Object error) => error),
        sale(lines: [
          const InvoiceLineInput(
              productId: 'P1', unitPrice: 7000, serials: [SerialInput('SN1')]),
        ]).then<Object>((value) => value, onError: (Object error) => error),
      ]);
      final succeeded = results.whereType<InvoiceOutcome>().length;
      expect(succeeded, 1, reason: '$results');
      final sold = await env.db.rawQuery(
          "SELECT COUNT(*) AS n FROM inv_invoices WHERE kind = 'sale'");
      expect(sold.first['n'], 1);
    });
  });

  group('الضمان والملخص', () {
    test('مطالبة ضمان تُفتح وتُحسم بقفل إصدار مرة واحدة', () async {
      await product('P1', serials: true, warrantyDays: 30);
      await purchase(lines: [
        const InvoiceLineInput(
            productId: 'P1', unitPrice: 5000, serials: [SerialInput('SN1')]),
      ]);
      final sold = await sale(lines: [
        const InvoiceLineInput(
            productId: 'P1', unitPrice: 7000, serials: [SerialInput('SN1')]),
      ]);
      final claim = await invoices.openWarrantyClaim(
          id: 'W1', serial: 'SN1', invoiceId: sold.invoiceId, note: 'عطل');
      expect(claim['status'], 'open');
      final resolved = await invoices.resolveWarrantyClaim('W1',
          status: 'replaced', expectedRevision: 0);
      expect(resolved['status'], 'replaced');
      await expectLater(
          invoices.resolveWarrantyClaim('W1',
              status: 'rejected', expectedRevision: 1),
          throwsStateError);
    });

    test('ملخص التجارة يعطي الأرباح والذمم والنقد منفصلة', () async {
      await product('P1');
      await purchase(lines: [
        const InvoiceLineInput(
            productId: 'P1', quantity: 4, unitPrice: 1000),
      ], paymentType: 'credit');
      await sale(lines: [
        const InvoiceLineInput(
            productId: 'P1', quantity: 2, unitPrice: 1500),
      ], paymentType: 'credit');
      final summary = await invoices.tradeSummary();
      expect(summary.salesTotal, 3000000000);
      expect(summary.salesProfit, 1000000000);
      expect(summary.purchasesTotal, 4000000000);
      expect(summary.receivableOutstanding, 3000000000);
      expect(summary.payableOutstanding, 4000000000);
      expect(summary.cashNet, 0);
    });
  });

  group('التوزيع الدقيق', () {
    test('allocate لا يفقد قيمة مع أوزان صفرية وسالبة', () {
      expect(InventoryInvoiceService.allocate(10, [1, 1, 1, 1]),
          [3, 3, 2, 2]);
      expect(InventoryInvoiceService.allocate(7, [0, 0]), [4, 3]);
      expect(InventoryInvoiceService.allocate(-7, [1, 2]), [-2, -5]);
      expect(
          InventoryInvoiceService.allocate(1000001, [3, 5, 7]).reduce((a, b) => a + b),
          1000001);
    });

    test('cumulativeShare يصل للإجمالي بالضبط عند اكتمال الكل', () {
      expect(InventoryInvoiceService.cumulativeShare(1000, 10, 10), 1000);
      expect(InventoryInvoiceService.cumulativeShare(1000, 0, 10), 0);
      var last = 0;
      var sum = 0;
      for (var i = 1; i <= 7; i++) {
        final current = InventoryInvoiceService.cumulativeShare(999, i, 7);
        sum += current - last;
        last = current;
      }
      expect(sum, 999);
    });
  });
}

@Tags(['integration'])
library;

import 'package:flutter_test/flutter_test.dart';
import 'package:wakeel_app/data/inventory/inventory_invoice_service.dart';
import 'package:wakeel_app/data/inventory/inventory_service.dart';
import 'package:wakeel_app/server/api_server.dart';
import 'package:wakeel_app/server/domain/inventory_routes.dart';

import '../support/relational_env.dart';

// فاتورة الشراء تستلم المخزون بنفسها؛ الاستلام اليدوي لنفس الفاتورة يجب أن يُرفض
// حتى لا تُضاف الكمية مرتين (قرار P2).
void main() {
  late RelationalEnv env;
  setUp(() async {
    env = RelationalEnv();
    await env.setUp();
  });
  tearDown(() => env.tearDown());

  test('الاستلام اليدوي لفاتورة شراء مسجّلة مرفوض ولا يغيّر الرصيد', () async {
    final now = DateTime.utc(2026, 2, 1, 10);
    final inv = InventoryService(db: env.db, now: () => now);
    final invoices = InventoryInvoiceService(db: env.db, now: () => now);
    await inv.createProduct(id: 'p1', name: 'راوتر');
    final out = await invoices.createPurchaseInvoice(
      opId: 'op_guard_1',
      paymentType: 'cash',
      paidAmount: 0,
      lines: const [InvoiceLineInput(productId: 'p1', quantity: 5, unitPrice: 1000)],
    );
    final before = await env.db.query('inv_stock', where: 'product_id = ?', whereArgs: ['p1']);
    expect((before.single['quantity'] as num).toDouble(), 5);

    await expectLater(
        assertManualReceiptAllowed(env.db, 'api', out.invoiceId), throwsA(isA<ApiError>()));
    await expectLater(
        assertManualReceiptAllowed(env.db, 'purchase_invoice', null), throwsA(isA<ApiError>()));
    // استلام يدوي بلا فاتورة (رصيد افتتاحي) مسموح.
    await assertManualReceiptAllowed(env.db, 'opening', null);
    await assertManualReceiptAllowed(env.db, 'api', 'not-an-invoice');
    final after = await env.db.query('inv_stock', where: 'product_id = ?', whereArgs: ['p1']);
    expect((after.single['quantity'] as num).toDouble(), 5);
  });
}

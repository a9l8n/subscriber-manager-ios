@Tags(['integration'])
library;

import 'package:flutter_test/flutter_test.dart';
import 'package:wakeel_app/data/inventory/inventory_service.dart';

import '../support/relational_env.dart';

void main() {
  test('توحيد الماك: أي فواصل تعطي نفس القيمة وغير الصالح يُرفض', () {
    expect(normalizeMac('aa-bb-cc-dd-ee-0f'), 'AA:BB:CC:DD:EE:0F');
    expect(normalizeMac('aabb.ccdd.ee0f'), 'AA:BB:CC:DD:EE:0F');
    expect(normalizeMac('  '), isNull);
    expect(() => normalizeMac('AA:BB'), throwsArgumentError);
    expect(() => normalizeMac('GG:BB:CC:DD:EE:0F'), throwsArgumentError);
  });

  late RelationalEnv env;
  late InventoryService inventory;
  late DateTime now;

  setUp(() async {
    env = RelationalEnv();
    await env.setUp();
    now = DateTime.utc(2026, 1, 10, 12);
    inventory = InventoryService(db: env.db, now: () => now);
  });

  tearDown(() => env.tearDown());

  Future<String> product({
    String id = 'P1',
    bool serials = false,
    String? barcode,
  }) async {
    await inventory.createProduct(
        id: id,
        name: 'منتج $id',
        barcode: barcode,
        trackSerials: serials);
    return id;
  }

  group('المتوسط المرجح', () {
    test('استلامان ثم إخراج ثم مرتجع بالتكلفة الأصلية', () async {
      await product();
      final first = await inventory.receiveStock(
          productId: 'P1',
          quantity: 10,
          unitCost: 1000,
          source: 'purchase',
          sourceId: 'INV-1');
      expect(first.avgCost, 1000);
      expect(first.totalCost, 10000);

      final second = await inventory.receiveStock(
          productId: 'P1',
          quantity: 10,
          unitCost: 2000,
          extraCost: 500,
          source: 'purchase',
          sourceId: 'INV-2');
      expect(second.avgCost, 1525);
      expect(second.totalCost, 20500);
      final balance = await inventory.stockOf('P1');
      expect(balance.quantity, 20);
      expect(balance.avgCost, 1525);

      final issue = await inventory.issueStock(
          productId: 'P1', quantity: 4, source: 'sale', sourceId: 'S1');
      expect(issue.unitCost, 1525);
      expect(issue.totalCost, 6100);
      expect((await inventory.stockOf('P1')).avgCost, 1525,
          reason: 'الإخراج لا يغيّر متوسط التكلفة');

      final returned = await inventory.returnQuantity(
          productId: 'P1',
          quantity: 4,
          originalUnitCost: 1525,
          source: 'sale_return',
          sourceId: 'R1');
      expect(returned.quantityAfter, 20);
      expect(returned.avgCost, 1525);

      final moves = await inventory.movements('P1');
      expect(moves.map((m) => m['kind']), ['in', 'in', 'out', 'return']);
      expect((await inventory.costHistory('P1')).length, 3,
          reason: 'الإخراج لا يكتب تكلفة جديدة');
    });

    test('المرتجع يعيد التكلفة الأصلية لا متوسط اليوم', () async {
      await product();
      await inventory.receiveStock(
          productId: 'P1', quantity: 10, unitCost: 1000, source: 'purchase');
      await inventory.receiveStock(
          productId: 'P1', quantity: 10, unitCost: 2000, source: 'purchase');
      expect((await inventory.stockOf('P1')).avgCost, 1500);

      final returned = await inventory.returnQuantity(
          productId: 'P1',
          quantity: 5,
          originalUnitCost: 1000,
          source: 'sale_return');
      expect(returned.quantityAfter, 25);
      expect(returned.avgCost, 1400, reason: '(30000 + 5000) / 25');
    });

    test('سجل التكلفة تاريخي والحركة السابقة لا تتغيّر', () async {
      await product();
      await inventory.receiveStock(
          productId: 'P1', quantity: 10, unitCost: 1000, source: 'purchase');
      await inventory.receiveStock(
          productId: 'P1', quantity: 10, unitCost: 3000, source: 'purchase');
      final moves = await inventory.movements('P1');
      expect(moves.first['total_cost_micro'],
          10 * 1000 * InventoryService.microPerDinar);
      final history = await inventory.costHistory('P1');
      expect(history.length, 2);
      expect((history.first['avg_after_micro'] as num).toInt(),
          1000 * InventoryService.microPerDinar);
    });

    test('الإخراج الكامل يستنفد التكلفة الكلية بلا بقايا تقريب', () async {
      await product();
      await inventory.receiveStock(
          productId: 'P1', quantity: 3, unitCost: 333.333333, source: 'purchase');
      final issue =
          await inventory.issueStock(productId: 'P1', quantity: 3, source: 'sale');
      final rows = await env.db.rawQuery(
          "SELECT total_cost_micro FROM inv_stock WHERE product_id = 'P1'");
      expect(rows.first['total_cost_micro'], 0);
      expect(issue.totalCost, closeTo(1000, 0.000001));
    });

    test('الرصيد غير الكافي يُرفض بلا كتابة', () async {
      await product();
      await inventory.receiveStock(
          productId: 'P1', quantity: 2, unitCost: 100, source: 'purchase');
      await expectLater(
          inventory.issueStock(productId: 'P1', quantity: 3, source: 'sale'),
          throwsStateError);
      expect((await inventory.stockOf('P1')).quantity, 2);
    });
  });

  group('الوحدات المسلسلة', () {
    test('التكلفة الفعلية لكل جهاز وتوزيع النقل بالباقي', () async {
      await product(serials: true);
      final receipts = await inventory.receiveSerializedUnits(
        productId: 'P1',
        units: [(serial: 'SN1', mac: null), (serial: 'SN2', mac: null)],
        unitCost: 5000,
        extraCost: 0.000001,
        source: 'purchase',
      );
      expect(receipts.length, 2);
      expect(receipts[0].unitCost, 5000.000001);
      expect(receipts[1].unitCost, 5000);
      expect((await inventory.stockOf('P1')).quantity, 2);
    });

    test('سيريال مكرر داخل الدفعة يلغيها كلها', () async {
      await product(serials: true);
      await expectLater(
        inventory.receiveSerializedUnits(
            productId: 'P1',
            units: [
              (serial: 'SN1', mac: null),
              (serial: 'SN1', mac: null),
            ],
            unitCost: 100,
            source: 'purchase'),
        throwsArgumentError,
      );
      expect((await inventory.stockOf('P1')).quantity, 0);
      expect(await inventory.units(productId: 'P1'), isEmpty);
    });

    test('بيع وإرجاع الوحدة يحفظ التكلفة الأصلية', () async {
      await product(serials: true);
      await inventory.receiveSerializedUnits(
          productId: 'P1',
          units: [(serial: 'SN1', mac: 'AA:BB:CC:DD:EE:01')],
          unitCost: 5000,
          source: 'purchase');
      final sale =
          await inventory.sellUnit(serial: 'SN1', source: 'sale', sourceId: 'S1');
      expect(sale.totalCost, 5000);
      expect((await inventory.unitBySerial('SN1'))['status'], 'sold');
      final returned =
          await inventory.returnUnit(serial: 'SN1', source: 'sale_return');
      expect(returned.unitCost, 5000);
      expect((await inventory.unitBySerial('SN1'))['status'], 'inStock');
      expect((await inventory.stockOf('P1')).quantity, 1);
    });

    test('كمية على منتج مسلسل أو وحدة غير موجودة مرفوضتان', () async {
      await product(serials: true);
      await expectLater(
          inventory.receiveStock(
              productId: 'P1', quantity: 1, unitCost: 10, source: 'purchase'),
          throwsStateError);
      await expectLater(
          inventory.sellUnit(serial: 'NOPE', source: 'sale'), throwsStateError);
    });

    test('الماك المكرر مرفوض برسالة واضحة', () async {
      await product(serials: true);
      await inventory.receiveSerializedUnits(
          productId: 'P1',
          units: [(serial: 'SN1', mac: 'AA:BB:CC:DD:EE:01')],
          unitCost: 10,
          source: 'purchase');
      await expectLater(
        inventory.receiveSerializedUnits(
            productId: 'P1',
            units: [(serial: 'SN2', mac: 'AA:BB:CC:DD:EE:01')],
            unitCost: 10,
            source: 'purchase'),
        throwsA(predicate((e) => '$e'.contains('الماك'))),
      );
    });

    test('الضمان: النهاية لا تسبق البداية', () async {
      await product(serials: true);
      await inventory.receiveSerializedUnits(
          productId: 'P1',
          units: [(serial: 'SN1', mac: null)],
          unitCost: 10,
          source: 'purchase');
      await expectLater(
          inventory.setUnitWarranty(
              serial: 'SN1',
              start: now,
              end: now.subtract(const Duration(days: 1))),
          throwsArgumentError);
      await inventory.setUnitWarranty(
          serial: 'SN1', start: now, end: now.add(const Duration(days: 365)));
      final unit = await inventory.unitBySerial('SN1');
      expect(unit['warranty_end'], isNotNull);
    });
  });

  group('الجرد وقفل الإصدار', () {
    test('فرق الجرد يسوّي الرصيد ويكتب الحركة', () async {
      await product();
      await inventory.receiveStock(
          productId: 'P1', quantity: 10, unitCost: 1000, source: 'purchase');
      final short = await inventory.countAdjustment(
          productId: 'P1', countedQuantity: 8, source: 'count');
      expect(short.difference, -2);
      expect(short.quantityAfter, 8);
      expect((await inventory.stockOf('P1')).quantity, 8);

      final over = await inventory.countAdjustment(
          productId: 'P1',
          countedQuantity: 12,
          unitCost: 1500,
          source: 'count');
      expect(over.difference, 4);
      expect(over.quantityAfter, 12);
      expect((await inventory.stockOf('P1')).avgCost,
          closeTo((8000 + 6000) / 12, 0.000001));
      final adjusts = (await inventory.movements('P1'))
          .where((m) => m['kind'] == 'adjust')
          .toList();
      expect(adjusts.length, 2);
      expect(adjusts.first['quantity'], -2);
    });

    test('تعديل المنتج بقفل إصدار', () async {
      await product();
      await expectLater(
          inventory.updateProduct('P1', expectedRevision: 5, name: 'x'),
          throwsStateError);
      final updated = await inventory
          .updateProduct('P1', expectedRevision: 0, name: 'اسم جديد');
      expect(updated['revision'], 1);
      expect(updated['name'], 'اسم جديد');
    });

    test('تغيير تتبع السيريال مع رصيد مرفوض', () async {
      await product();
      await inventory.receiveStock(
          productId: 'P1', quantity: 1, unitCost: 10, source: 'purchase');
      await expectLater(
          inventory.updateProduct('P1', expectedRevision: 0, trackSerials: true),
          throwsStateError);
    });

    test('باركود المنتج فريد', () async {
      await product(id: 'P1', barcode: 'BC-1');
      await expectLater(product(id: 'P2', barcode: 'BC-1'), throwsStateError);
    });
  });
}

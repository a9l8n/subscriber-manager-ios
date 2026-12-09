import 'package:sqflite/sqflite.dart';

import '../db/unit_of_work.dart';

/// نتيجة استلام كمية في المخزون (كل المبالغ بالدينار بعد التحويل من الميكرو).
class StockReceipt {
  const StockReceipt({
    required this.quantity,
    required this.unitCost,
    required this.extraCost,
    required this.totalCost,
    required this.avgCost,
    required this.quantityAfter,
  });

  final double quantity;

  /// التكلفة الفعلية للوحدة شاملة حصة تكاليف النقل.
  final double unitCost;
  final double extraCost;
  final double totalCost;
  final double avgCost;
  final double quantityAfter;
}

class StockIssue {
  const StockIssue({
    required this.quantity,
    required this.unitCost,
    required this.totalCost,
    required this.quantityAfter,
  });

  final double quantity;
  final double unitCost;
  final double totalCost;
  final double quantityAfter;
}

class StockCount {
  const StockCount({
    required this.difference,
    required this.avgCost,
    required this.quantityAfter,
  });

  final double difference;
  final double avgCost;
  final double quantityAfter;
}

/// خدمات المخزون المركزية (CS6) فوق القاعدة العلائقية:
///
/// - **تقييم مزدوج:** المتوسط المرجح المتحرك للمنتجات العامة غير المسلسلة،
///   والتكلفة الفعلية المحددة لكل وحدة مسلسلة (`inv_units.unit_cost_micro`).
/// - **تكاليف النقل:** تُضاف إلى تكلفة الاستلام وتُوزَّع على الوحدات بالتساوي
///   مع توزيع الباقي على أول الوحدات، فلا يضيع أي ميكرو.
/// - **المرتجع:** يُعاد بالتكلفة الأصلية للفاتورة/الوحدة لا بمتوسط اليوم،
///   ويُحدَّث المتوسط بحسبها.
/// - **سجل تاريخي:** كل تغيير تكلفة يُكتب في `inv_cost_history`، وأرباح
///   المبيعات السابقة لا تُعدَّل عند تغيّر سعر الشراء.
/// - **دقة:** المبالغ أعداد صحيحة بالميكرو-دينار؛ التقريب يحدث عند القسمة فقط.
/// - لا يمس أي جدول مالي أو مشتركين، ولا يرسل أي شيء للشبكة.
/// يوحّد عنوان الماك إلى `AA:BB:CC:DD:EE:FF`. فارغ = null، وغير الصالح خطأ.
String? normalizeMac(String? raw) {
  final value = (raw ?? '').trim();
  if (value.isEmpty) return null;
  final hex = value.replaceAll(RegExp(r'[:\-. ]'), '').toUpperCase();
  if (!RegExp(r'^[0-9A-F]{12}$').hasMatch(hex)) {
    throw ArgumentError('عنوان ماك غير صالح: $value');
  }
  return [for (var i = 0; i < 12; i += 2) hex.substring(i, i + 2)].join(':');
}

class InventoryService {
  InventoryService({required this.db, DateTime Function()? now})
      : _now = now ?? DateTime.now;

  final Database db;
  final DateTime Function() _now;

  static const int microPerDinar = 1000000;

  static int toMicro(num amount) => (amount * microPerDinar).round();
  static double fromMicro(int amount) => amount / microPerDinar;

  String get _stamp => _now().toUtc().toIso8601String();

  // ───────── المنتجات ─────────

  Future<Map<String, Object?>> createProduct({
    required String id,
    required String name,
    String? category,
    String? barcode,
    String unit = 'piece',
    double salePrice = 0,
    bool trackSerials = false,
    double minStock = 0,
    int warrantyDays = 0,
  }) =>
      UnitOfWork(db).run((txn) async {
        _requireWarrantyDays(warrantyDays);
        final productId = id.trim();
        final productName = name.trim();
        if (productId.isEmpty) throw ArgumentError('معرّف المنتج مطلوب');
        if (productName.isEmpty) throw ArgumentError('اسم المنتج مطلوب');
        if (salePrice < 0 || minStock < 0) {
          throw ArgumentError('السعر والحد الأدنى لا يقبلان قيمة سالبة');
        }
        final stamp = _stamp;
        try {
          await txn.insert('inv_products', {
            'id': productId,
            'name': productName,
            'category': category,
            'barcode': (barcode ?? '').trim().isEmpty ? null : barcode!.trim(),
            'unit': unit,
            'sale_price': salePrice,
            'track_serials': trackSerials ? 1 : 0,
            'min_stock': minStock,
            'warranty_days': warrantyDays,
            'active': 1,
            'revision': 0,
            'created_at': stamp,
            'updated_at': stamp,
          });
        } on DatabaseException catch (error) {
          if (error.isUniqueConstraintError()) {
            throw StateError('باركود المنتج مستخدم مسبقاً');
          }
          rethrow;
        }
        await txn.insert('inv_stock', {
          'product_id': productId,
          'quantity': 0,
          'avg_cost_micro': 0,
          'updated_at': stamp,
        });
        return (await txn.query('inv_products',
                where: 'id = ?', whereArgs: [productId], limit: 1))
            .first;
      });

  Future<Map<String, Object?>> product(String id) async {
    final rows = await db.query('inv_products',
        where: 'id = ?', whereArgs: [id], limit: 1);
    if (rows.isEmpty) throw StateError('المنتج غير موجود');
    return rows.first;
  }

  Future<({int total, List<Map<String, Object?>> items})> products({
    String query = '',
    int limit = 50,
    int offset = 0,
  }) async {
    final q = query.trim();
    final where = q.isEmpty
        ? null
        : "(name LIKE ? ESCAPE '\\' OR barcode LIKE ? ESCAPE '\\' OR category LIKE ? ESCAPE '\\')";
    final like = '%${q.replaceAll('\\', '\\\\').replaceAll('%', '\\%').replaceAll('_', '\\_')}%';
    final args = q.isEmpty ? null : [like, like, like];
    final totalRows = await db.rawQuery(
        'SELECT COUNT(*) AS n FROM inv_products${where == null ? '' : ' WHERE $where'}',
        args);
    final items = await db.query('inv_products',
        where: where,
        whereArgs: args,
        orderBy: 'name ASC, id ASC',
        limit: limit,
        offset: offset);
    return (
      total: ((totalRows.first['n'] as num?) ?? 0).toInt(),
      items: items,
    );
  }

  Future<Map<String, Object?>> updateProduct(
    String id, {
    required int expectedRevision,
    String? name,
    String? category,
    String? barcode,
    double? salePrice,
    double? minStock,
    bool? active,
    bool? trackSerials,
    int? warrantyDays,
  }) =>
      UnitOfWork(db).run((txn) async {
        if (warrantyDays != null) _requireWarrantyDays(warrantyDays);
        final rows = await txn.query('inv_products',
            where: 'id = ?', whereArgs: [id], limit: 1);
        if (rows.isEmpty) throw StateError('المنتج غير موجود');
        final current = rows.first;
        final revision = (current['revision'] as num?)?.toInt() ?? 0;
        if (revision != expectedRevision) {
          throw StateError('stale_revision');
        }
        if (trackSerials != null &&
            trackSerials != ((current['track_serials'] as num?)?.toInt() == 1)) {
          final balance = await _balance(txn, id);
          if (balance.quantity != 0) {
            throw StateError(
                'لا يمكن تغيير تتبع السيريال لمنتج له رصيد أو وحدات');
          }
        }
        if (salePrice != null && salePrice < 0) {
          throw ArgumentError('السعر لا يقبل قيمة سالبة');
        }
        if (minStock != null && minStock < 0) {
          throw ArgumentError('الحد الأدنى لا يقبل قيمة سالبة');
        }
        try {
          await txn.update(
            'inv_products',
            {
              if (name != null) 'name': name.trim(),
              if (category != null) 'category': category,
              if (barcode != null)
                'barcode': barcode.trim().isEmpty ? null : barcode.trim(),
              if (salePrice != null) 'sale_price': salePrice,
              if (minStock != null) 'min_stock': minStock,
              if (warrantyDays != null) 'warranty_days': warrantyDays,
              if (active != null) 'active': active ? 1 : 0,
              if (trackSerials != null) 'track_serials': trackSerials ? 1 : 0,
              'revision': revision + 1,
              'updated_at': _stamp,
            },
            where: 'id = ? AND revision = ?',
            whereArgs: [id, revision],
          );
        } on DatabaseException catch (error) {
          if (error.isUniqueConstraintError()) {
            throw StateError('باركود المنتج مستخدم مسبقاً');
          }
          rethrow;
        }
        return (await txn.query('inv_products',
                where: 'id = ?', whereArgs: [id], limit: 1))
            .first;
      });

  static void _requireWarrantyDays(int days) {
    if (days < 0 || days > 3650) {
      throw ArgumentError.value(days, 'warrantyDays');
    }
  }

  // ───────── الأرصدة ─────────

  Future<({double quantity, double avgCost})> stockOf(String productId) async {
    final rows = await db.query('inv_stock',
        where: 'product_id = ?', whereArgs: [productId], limit: 1);
    if (rows.isEmpty) return (quantity: 0.0, avgCost: 0.0);
    return (
      quantity: ((rows.first['quantity'] as num?) ?? 0).toDouble(),
      avgCost: fromMicro(((rows.first['avg_cost_micro'] as num?) ?? 0).toInt()),
    );
  }

  Future<List<Map<String, Object?>>> stockPage({int limit = 100, int offset = 0}) =>
      db.rawQuery('''
        SELECT s.product_id, p.name, p.category, p.unit, p.track_serials,
               s.quantity, s.avg_cost_micro, s.updated_at
        FROM inv_stock s JOIN inv_products p ON p.id = s.product_id
        ORDER BY p.name ASC, p.id ASC LIMIT ? OFFSET ?
      ''', [limit, offset]);

  // ───────── الاستلام ─────────

  Future<StockReceipt> receiveStock({
    required String productId,
    required double quantity,
    required double unitCost,
    double extraCost = 0,
    required String source,
    String? sourceId,
    String? note,
  }) =>
      UnitOfWork(db).run((txn) => receiveStockInTxn(
            txn,
            productId: productId,
            quantity: quantity,
            unitCost: unitCost,
            extraCost: extraCost,
            source: source,
            sourceId: sourceId,
            note: note,
          ));

  /// نفس الاستلام داخل معاملة يملكها المستدعي (فاتورة ذرّية).
  Future<StockReceipt> receiveStockInTxn(
    UnitOfWorkTxn txn, {
    required String productId,
    required double quantity,
    required double unitCost,
    double extraCost = 0,
    required String source,
    String? sourceId,
    String? note,
    int? exactAddedMicro,
  }) async {
    final product = await _productRow(txn, productId);
    if (((product['track_serials'] as num?) ?? 0).toInt() != 0) {
      throw StateError('هذا المنتج يُستلم بوحدات مسلسلة، لا بكمية');
    }
    return _receiveQuantity(txn,
        productId: productId,
        quantity: quantity,
        unitCostMicro: toMicro(unitCost),
        extraCostMicro: toMicro(extraCost),
        source: source,
        sourceId: sourceId,
        note: note,
        exactAddedMicro: exactAddedMicro);
  }

  /// استلام وحدات مسلسلة بتكلفة فعلية لكل جهاز؛ تكلفة النقل الإضافية تُوزَّع
  /// على الوحدات بالتساوي مع توزيع الباقي، والدفعة كلها ذرّية.
  Future<List<StockReceipt>> receiveSerializedUnits({
    required String productId,
    required List<({String serial, String? mac})> units,
    required double unitCost,
    double extraCost = 0,
    required String source,
    String? sourceId,
    String? note,
  }) =>
      UnitOfWork(db).run((txn) => receiveSerializedUnitsInTxn(
            txn,
            productId: productId,
            units: units,
            unitCost: unitCost,
            extraCost: extraCost,
            source: source,
            sourceId: sourceId,
            note: note,
          ));

  /// نفس استلام الوحدات المسلسلة داخل معاملة يملكها المستدعي.
  Future<List<StockReceipt>> receiveSerializedUnitsInTxn(
    UnitOfWorkTxn txn, {
    required String productId,
    required List<({String serial, String? mac})> units,
    required double unitCost,
    double extraCost = 0,
    required String source,
    String? sourceId,
    String? note,
    int? exactUnitCostMicro,
    int? exactExtraCostMicro,
  }) async {
    final product = await _productRow(txn, productId);
    if (((product['track_serials'] as num?) ?? 0).toInt() == 0) {
      throw StateError('هذا المنتج لا يتتبع السيريال');
    }
    if (units.isEmpty) throw ArgumentError('لا وحدات في الاستلام');
    if (unitCost < 0 || extraCost < 0) {
      throw ArgumentError('التكلفة لا تقبل قيمة سالبة');
    }
    final serials = <String>{};
    for (final unit in units) {
      final serial = unit.serial.trim();
      if (serial.isEmpty) throw ArgumentError('السيريال مطلوب');
      if (!serials.add(serial)) {
        throw ArgumentError('سيريال مكرر داخل نفس الدفعة: $serial');
      }
    }
    final unitCostMicro = exactUnitCostMicro ?? toMicro(unitCost);
    final extraMicro = exactExtraCostMicro ?? toMicro(extraCost);
    if (unitCostMicro < 0 || extraMicro < 0) {
      throw ArgumentError('التكلفة لا تقبل قيمة سالبة');
    }
    final base = extraMicro ~/ units.length;
    final remainder = extraMicro % units.length;
    final stamp = _stamp;
    final results = <StockReceipt>[];
    for (var i = 0; i < units.length; i++) {
      final unit = units[i];
      final cost = unitCostMicro + base + (i < remainder ? 1 : 0);
      final unitId = 'u_${unit.serial.trim()}';
      try {
        await txn.insert('inv_units', {
          'id': unitId,
          'product_id': productId,
          'serial': unit.serial.trim(),
          'mac': normalizeMac(unit.mac),
          'unit_cost_micro': cost,
          'status': 'inStock',
          'purchase_ref': sourceId,
          'revision': 0,
          'created_at': stamp,
          'updated_at': stamp,
        });
      } on DatabaseException catch (error) {
        if (error.isUniqueConstraintError()) {
          final existingSerial = await txn.query('inv_units',
              where: 'serial = ?',
              whereArgs: [unit.serial.trim()],
              limit: 1);
          if (existingSerial.isNotEmpty) {
            throw StateError(
                'السيريال مسجّل مسبقاً: ${unit.serial.trim()}');
          }
          throw StateError('الماك مسجّل مسبقاً: ${unit.mac}');
        }
        rethrow;
      }
      final balance = await _balance(txn, productId);
      final newQuantity = balance.quantity + 1;
      final newTotal = balance.totalCostMicro + cost;
      final newAvg = divideRounded(newTotal, newQuantity);
      await txn.update(
        'inv_stock',
        {
          'quantity': newQuantity,
          'avg_cost_micro': newAvg,
          'total_cost_micro': newTotal,
          'updated_at': stamp,
        },
        where: 'product_id = ?',
        whereArgs: [productId],
      );
      await txn.insert('inv_movements', {
        'product_id': productId,
        'unit_id': unitId,
        'kind': 'in',
        'quantity': 1.0,
        'unit_cost_micro': cost,
        'total_cost_micro': cost,
        'source': source,
        'source_id': sourceId,
        'at': stamp,
        'note': note,
      });
      await txn.insert('inv_cost_history', {
        'product_id': productId,
        'unit_id': unitId,
        'quantity': 1.0,
        'unit_cost_micro': cost,
        'avg_after_micro': newAvg,
        'qty_after': newQuantity,
        'source': source,
        'source_id': sourceId,
        'at': stamp,
      });
      results.add(StockReceipt(
        quantity: 1,
        unitCost: fromMicro(cost),
        extraCost: fromMicro(base + (i < remainder ? 1 : 0)),
        totalCost: fromMicro(cost),
        avgCost: fromMicro(newAvg),
        quantityAfter: newQuantity,
      ));
    }
    return results;
  }

  Future<StockReceipt> _receiveQuantity(
    UnitOfWorkTxn txn, {
    required String productId,
    required double quantity,
    required int unitCostMicro,
    required int extraCostMicro,
    required String source,
    String? sourceId,
    String? note,
    int? exactAddedMicro,
  }) async {
    if (!(quantity > 0)) throw ArgumentError('الكمية يجب أن تكون أكبر من صفر');
    if (unitCostMicro < 0 || extraCostMicro < 0) {
      throw ArgumentError('التكلفة لا تقبل قيمة سالبة');
    }
    final balance = await _balance(txn, productId);
    final addedMicro =
        exactAddedMicro ?? (quantity * unitCostMicro).round() + extraCostMicro;
    if (addedMicro < 0) throw ArgumentError('التكلفة لا تقبل قيمة سالبة');
    final newQuantity = balance.quantity + quantity;
    final newTotal = balance.totalCostMicro + addedMicro;
    final newAvg = divideRounded(newTotal, newQuantity);
    final stamp = _stamp;
    await txn.update(
      'inv_stock',
      {
        'quantity': newQuantity,
        'avg_cost_micro': newAvg,
        'total_cost_micro': newTotal,
        'updated_at': stamp,
      },
      where: 'product_id = ?',
      whereArgs: [productId],
    );
    await txn.insert('inv_movements', {
      'product_id': productId,
      'kind': 'in',
      'quantity': quantity,
      'unit_cost_micro': (addedMicro / quantity).round(),
      'total_cost_micro': addedMicro,
      'source': source,
      'source_id': sourceId,
      'at': stamp,
      'note': note,
    });
    await txn.insert('inv_cost_history', {
      'product_id': productId,
      'quantity': quantity,
      'unit_cost_micro': (addedMicro / quantity).round(),
      'avg_after_micro': newAvg,
      'qty_after': newQuantity,
      'source': source,
      'source_id': sourceId,
      'at': stamp,
    });
    return StockReceipt(
      quantity: quantity,
      unitCost: fromMicro((addedMicro / quantity).round()),
      extraCost: fromMicro(extraCostMicro),
      totalCost: fromMicro(addedMicro),
      avgCost: fromMicro(newAvg),
      quantityAfter: newQuantity,
    );
  }

  // ───────── الإخراج والبيع ─────────

  Future<StockIssue> issueStock({
    required String productId,
    required double quantity,
    required String source,
    String? sourceId,
    String? note,
  }) =>
      UnitOfWork(db).run((txn) => issueStockInTxn(
            txn,
            productId: productId,
            quantity: quantity,
            source: source,
            sourceId: sourceId,
            note: note,
          ));

  /// نفس الإخراج داخل معاملة يملكها المستدعي.
  Future<StockIssue> issueStockInTxn(
    UnitOfWorkTxn txn, {
    required String productId,
    required double quantity,
    required String source,
    String? sourceId,
    String? note,
  }) async {
    final product = await _productRow(txn, productId);
    if (((product['track_serials'] as num?) ?? 0).toInt() != 0) {
      throw StateError('هذا المنتج يُباع بوحدات مسلسلة، لا بكمية');
    }
    if (!(quantity > 0)) throw ArgumentError('الكمية يجب أن تكون أكبر من صفر');
    final balance = await _balance(txn, productId);
    if (balance.quantity < quantity) {
      throw StateError('الرصيد غير كافٍ');
    }
    // تكلفة الإخراج من التكلفة الكلية المحفوظة نفسها: لا انحراف تراكمي.
    final totalMicro = quantity == balance.quantity
        ? balance.totalCostMicro
        : (balance.totalCostMicro * (quantity / balance.quantity)).round();
    final effectiveUnit = divideRounded(totalMicro, quantity);
    final newQuantity = balance.quantity - quantity;
    final newTotal = balance.totalCostMicro - totalMicro;
    final newAvg =
        newQuantity == 0 ? 0 : divideRounded(newTotal, newQuantity);
    final stamp = _stamp;
    await txn.update(
      'inv_stock',
      {
        'quantity': newQuantity,
        'avg_cost_micro': newAvg,
        'total_cost_micro': newTotal,
        'updated_at': stamp,
      },
      where: 'product_id = ?',
      whereArgs: [productId],
    );
    await txn.insert('inv_movements', {
      'product_id': productId,
      'kind': 'out',
      'quantity': quantity,
      'unit_cost_micro': effectiveUnit,
      'total_cost_micro': totalMicro,
      'source': source,
      'source_id': sourceId,
      'at': stamp,
      'note': note,
    });
    return StockIssue(
      quantity: quantity,
      unitCost: fromMicro(effectiveUnit),
      totalCost: fromMicro(totalMicro),
      quantityAfter: newQuantity,
    );
  }

  /// بيع وحدة مسلسلة بتكلفتها الفعلية المحددة (لا بالمتوسط).
  Future<StockIssue> sellUnit({
    required String serial,
    required String source,
    String? sourceId,
    String? note,
  }) =>
      UnitOfWork(db).run((txn) => sellUnitInTxn(txn,
          serial: serial, source: source, sourceId: sourceId, note: note));

  /// نفس بيع الوحدة داخل معاملة يملكها المستدعي؛ القفل التفاؤلي على
  /// `status = 'inStock'` يمنع بيع الجهاز نفسه مرتين حتى مع تزامن.
  Future<StockIssue> sellUnitInTxn(
    UnitOfWorkTxn txn, {
    required String serial,
    required String source,
    String? sourceId,
    String? note,
  }) async {
    final unit = await _unitRow(txn, serial);
    if ('${unit['status']}' != 'inStock') {
      throw StateError('الوحدة ليست في المخزون (${unit['status']})');
    }
    final productId = '${unit['product_id']}';
    final cost = ((unit['unit_cost_micro'] as num?) ?? 0).toInt();
    final stamp = _stamp;
    final changed = await txn.update(
      'inv_units',
      {
        'status': 'sold',
        'sale_ref': sourceId,
        'revision': ((unit['revision'] as num?)?.toInt() ?? 0) + 1,
        'updated_at': stamp,
      },
      where: "id = ? AND status = 'inStock'",
      whereArgs: [unit['id']],
    );
    if (changed != 1) throw StateError('تغيّرت حالة الوحدة أثناء البيع');
    final balance = await _balance(txn, productId);
    if (balance.quantity < 1) {
      throw StateError('رصيد المنتج لا يطابق الوحدة');
    }
    final newQuantity = balance.quantity - 1;
    final newTotal = balance.totalCostMicro - cost;
    final newAvg =
        newQuantity == 0 ? 0 : divideRounded(newTotal, newQuantity);
    await txn.update(
      'inv_stock',
      {
        'quantity': newQuantity,
        'avg_cost_micro': newAvg,
        'total_cost_micro': newTotal,
        'updated_at': stamp,
      },
      where: 'product_id = ?',
      whereArgs: [productId],
    );
    await txn.insert('inv_movements', {
      'product_id': productId,
      'unit_id': unit['id'],
      'kind': 'out',
      'quantity': 1.0,
      'unit_cost_micro': cost,
      'total_cost_micro': cost,
      'source': source,
      'source_id': sourceId,
      'at': stamp,
      'note': note,
    });
    return StockIssue(
      quantity: 1,
      unitCost: fromMicro(cost),
      totalCost: fromMicro(cost),
      quantityAfter: newQuantity,
    );
  }

  // ───────── المرتجعات ─────────

  /// مرتجع كمية بالتكلفة الأصلية للفاتورة الأصلية، لا بمتوسط اليوم.
  Future<StockReceipt> returnQuantity({
    required String productId,
    required double quantity,
    required double originalUnitCost,
    required String source,
    String? sourceId,
    String? note,
  }) =>
      UnitOfWork(db).run((txn) => returnQuantityInTxn(
            txn,
            productId: productId,
            quantity: quantity,
            originalUnitCost: originalUnitCost,
            source: source,
            sourceId: sourceId,
            note: note,
          ));

  /// نفس مرتجع الكمية داخل معاملة يملكها المستدعي.
  Future<StockReceipt> returnQuantityInTxn(
    UnitOfWorkTxn txn, {
    required String productId,
    required double quantity,
    required double originalUnitCost,
    required String source,
    String? sourceId,
    String? note,
    int? exactReturnedMicro,
  }) async {
    if (!(quantity > 0)) throw ArgumentError('الكمية يجب أن تكون أكبر من صفر');
    final originalMicro = toMicro(originalUnitCost);
    if (originalMicro < 0) throw ArgumentError('التكلفة لا تقبل قيمة سالبة');
    await _requireQuantityProduct(txn, productId);
    final balance = await _balance(txn, productId);
    final returnedMicro = exactReturnedMicro ?? (quantity * originalMicro).round();
    if (returnedMicro < 0) throw ArgumentError('التكلفة لا تقبل قيمة سالبة');
    final newQuantity = balance.quantity + quantity;
    final newTotal = balance.totalCostMicro + returnedMicro;
    final newAvg = divideRounded(newTotal, newQuantity);
    final stamp = _stamp;
    await txn.update(
      'inv_stock',
      {
        'quantity': newQuantity,
        'avg_cost_micro': newAvg,
        'total_cost_micro': newTotal,
        'updated_at': stamp,
      },
      where: 'product_id = ?',
      whereArgs: [productId],
    );
    await txn.insert('inv_movements', {
      'product_id': productId,
      'kind': 'return',
      'quantity': quantity,
      'unit_cost_micro': originalMicro,
      'total_cost_micro': returnedMicro,
      'source': source,
      'source_id': sourceId,
      'at': stamp,
      'note': note,
    });
    await txn.insert('inv_cost_history', {
      'product_id': productId,
      'quantity': quantity,
      'unit_cost_micro': originalMicro,
      'avg_after_micro': newAvg,
      'qty_after': newQuantity,
      'source': source,
      'source_id': sourceId,
      'at': stamp,
    });
    return StockReceipt(
      quantity: quantity,
      unitCost: fromMicro(originalMicro),
      extraCost: 0,
      totalCost: fromMicro(returnedMicro),
      avgCost: fromMicro(newAvg),
      quantityAfter: newQuantity,
    );
  }

  /// مرتجع وحدة مسلسلة يحفظ تكلفتها الأصلية ويعيدها للمخزون.
  Future<StockReceipt> returnUnit({
    required String serial,
    required String source,
    String? sourceId,
    String? note,
  }) =>
      UnitOfWork(db).run((txn) => returnUnitInTxn(txn,
          serial: serial, source: source, sourceId: sourceId, note: note));

  /// نفس مرتجع الوحدة داخل معاملة يملكها المستدعي.
  Future<StockReceipt> returnUnitInTxn(
    UnitOfWorkTxn txn, {
    required String serial,
    required String source,
    String? sourceId,
    String? note,
  }) async {
    final unit = await _unitRow(txn, serial);
    final status = '${unit['status']}';
    if (status != 'sold' && status != 'damaged') {
      throw StateError('لا يمكن إرجاع وحدة بحالة $status');
    }
    final productId = '${unit['product_id']}';
    final cost = ((unit['unit_cost_micro'] as num?) ?? 0).toInt();
    final stamp = _stamp;
    final changed = await txn.update(
      'inv_units',
      {
        'status': 'inStock',
        'sale_ref': null,
        'revision': ((unit['revision'] as num?)?.toInt() ?? 0) + 1,
        'updated_at': stamp,
      },
      where: 'id = ? AND status = ?',
      whereArgs: [unit['id'], status],
    );
    if (changed != 1) throw StateError('تغيّرت حالة الوحدة أثناء الإرجاع');
    final balance = await _balance(txn, productId);
    final newQuantity = balance.quantity + 1;
    final newTotal = balance.totalCostMicro + cost;
    final newAvg = divideRounded(newTotal, newQuantity);
    await txn.update(
      'inv_stock',
      {
        'quantity': newQuantity,
        'avg_cost_micro': newAvg,
        'total_cost_micro': newTotal,
        'updated_at': stamp,
      },
      where: 'product_id = ?',
      whereArgs: [productId],
    );
    await txn.insert('inv_movements', {
      'product_id': productId,
      'unit_id': unit['id'],
      'kind': 'return',
      'quantity': 1.0,
      'unit_cost_micro': cost,
      'total_cost_micro': cost,
      'source': source,
      'source_id': sourceId,
      'at': stamp,
      'note': note,
    });
    await txn.insert('inv_cost_history', {
      'product_id': productId,
      'unit_id': unit['id'],
      'quantity': 1.0,
      'unit_cost_micro': cost,
      'avg_after_micro': newAvg,
      'qty_after': newQuantity,
      'source': source,
      'source_id': sourceId,
      'at': stamp,
    });
    return StockReceipt(
      quantity: 1,
      unitCost: fromMicro(cost),
      extraCost: 0,
      totalCost: fromMicro(cost),
      avgCost: fromMicro(newAvg),
      quantityAfter: newQuantity,
    );
  }

  /// إرجاع كمية إلى المورد بالتكلفة الأصلية: عكس استلام.
  Future<StockIssue> reverseReceiptQuantityInTxn(
    UnitOfWorkTxn txn, {
    required String productId,
    required double quantity,
    required double originalUnitCost,
    required String source,
    String? sourceId,
    String? note,
    int? exactRemovedMicro,
    bool atBookCost = false,
  }) async {
    if (!(quantity > 0)) throw ArgumentError('الكمية يجب أن تكون أكبر من صفر');
    var originalMicro = toMicro(originalUnitCost);
    if (originalMicro < 0) throw ArgumentError('التكلفة لا تقبل قيمة سالبة');
    await _requireQuantityProduct(txn, productId);
    final balance = await _balance(txn, productId);
    if (balance.quantity < quantity) throw StateError('الرصيد غير كافٍ');
    // الدفترية: حصة الكمية من التكلفة الكلية الحالية؛ استنفاد الرصيد يأخذها كلها.
    final bookMicro = balance.quantity == quantity
        ? balance.totalCostMicro
        : (balance.totalCostMicro * quantity / balance.quantity).round();
    final removedMicro = atBookCost
        ? bookMicro
        : exactRemovedMicro ?? (quantity * originalMicro).round();
    if (atBookCost) originalMicro = divideRounded(removedMicro, quantity);
    final newQuantity = balance.quantity - quantity;
    final newTotal = balance.totalCostMicro - removedMicro;
    // إخراج التكلفة الأصلية من وعاء المتوسط قد يترك قيمة سالبة أو قيمة بلا
    // كمية؛ لا سياسة معتمدة لفرق السعر، فيُرفض بدل إفساد التقييم.
    if (newTotal < 0 || (newQuantity == 0 && newTotal != 0)) {
      throw StateError(
          'تعذّر إرجاع الكمية للمورد بتكلفتها الأصلية دون إفساد تقييم المخزون');
    }
    final newAvg =
        newQuantity == 0 ? 0 : divideRounded(newTotal, newQuantity);
    final stamp = _stamp;
    await txn.update(
      'inv_stock',
      {
        'quantity': newQuantity,
        'avg_cost_micro': newAvg,
        'total_cost_micro': newTotal,
        'updated_at': stamp,
      },
      where: 'product_id = ?',
      whereArgs: [productId],
    );
    await txn.insert('inv_movements', {
      'product_id': productId,
      'kind': 'out',
      'quantity': quantity,
      'unit_cost_micro': originalMicro,
      'total_cost_micro': removedMicro,
      'source': source,
      'source_id': sourceId,
      'at': stamp,
      'note': note,
    });
    await txn.insert('inv_cost_history', {
      'product_id': productId,
      'quantity': -quantity,
      'unit_cost_micro': originalMicro,
      'avg_after_micro': newAvg,
      'qty_after': newQuantity,
      'source': source,
      'source_id': sourceId,
      'at': stamp,
    });
    return StockIssue(
      quantity: quantity,
      unitCost: fromMicro(originalMicro),
      totalCost: fromMicro(removedMicro),
      quantityAfter: newQuantity,
    );
  }

  /// إرجاع وحدة إلى المورد: تُخرَج من الرصيد وتُوسم returned بنفس التكلفة.
  Future<StockIssue> reverseReceiptUnitInTxn(
    UnitOfWorkTxn txn, {
    required String serial,
    required String source,
    String? sourceId,
    String? note,
  }) async {
    final unit = await _unitRow(txn, serial);
    if ('${unit['status']}' != 'inStock') {
      throw StateError('الوحدة ليست في المخزون (${unit['status']})');
    }
    final productId = '${unit['product_id']}';
    final cost = ((unit['unit_cost_micro'] as num?) ?? 0).toInt();
    final stamp = _stamp;
    final changed = await txn.update(
      'inv_units',
      {
        'status': 'returned',
        'revision': ((unit['revision'] as num?)?.toInt() ?? 0) + 1,
        'updated_at': stamp,
      },
      where: "id = ? AND status = 'inStock'",
      whereArgs: [unit['id']],
    );
    if (changed != 1) throw StateError('تغيّرت حالة الوحدة أثناء الإرجاع للمورد');
    final balance = await _balance(txn, productId);
    if (balance.quantity < 1) {
      throw StateError('رصيد المنتج لا يطابق الوحدة');
    }
    final newQuantity = balance.quantity - 1;
    final newTotal = balance.totalCostMicro - cost;
    final newAvg =
        newQuantity == 0 ? 0 : divideRounded(newTotal, newQuantity);
    await txn.update(
      'inv_stock',
      {
        'quantity': newQuantity,
        'avg_cost_micro': newAvg,
        'total_cost_micro': newTotal,
        'updated_at': stamp,
      },
      where: 'product_id = ?',
      whereArgs: [productId],
    );
    await txn.insert('inv_movements', {
      'product_id': productId,
      'unit_id': unit['id'],
      'kind': 'out',
      'quantity': 1.0,
      'unit_cost_micro': cost,
      'total_cost_micro': cost,
      'source': source,
      'source_id': sourceId,
      'at': stamp,
      'note': note,
    });
    return StockIssue(
      quantity: 1,
      unitCost: fromMicro(cost),
      totalCost: fromMicro(cost),
      quantityAfter: newQuantity,
    );
  }

  // ───────── الجرد ─────────

  /// تسوية فرق الجرد: الزيادة تُقيَّم بالتكلفة المحددة أو المتوسط، والنقص
  /// يُخرج بالمتوسط الحالي. الرصيد بعدها = الكمية المعدودة دائماً.
  Future<StockCount> countAdjustment({
    required String productId,
    required double countedQuantity,
    double? unitCost,
    required String source,
    String? sourceId,
    String? note,
  }) =>
      UnitOfWork(db).run((txn) => countAdjustmentInTxn(
            txn,
            productId: productId,
            countedQuantity: countedQuantity,
            unitCost: unitCost,
            source: source,
            sourceId: sourceId,
            note: note,
          ));

  /// نفس تسوية الجرد داخل معاملة يملكها المستدعي.
  Future<StockCount> countAdjustmentInTxn(
    UnitOfWorkTxn txn, {
    required String productId,
    required double countedQuantity,
    double? unitCost,
    required String source,
    String? sourceId,
    String? note,
  }) async {
    if (countedQuantity < 0) throw ArgumentError('الكمية لا تقبل قيمة سالبة');
    await _requireQuantityProduct(txn, productId);
    final balance = await _balance(txn, productId);
    final difference = countedQuantity - balance.quantity;
    final stamp = _stamp;
    if (difference == 0) {
      return StockCount(
        difference: 0,
        avgCost: fromMicro(balance.avgCostMicro),
        quantityAfter: countedQuantity,
      );
    }
    var totalMicro = balance.totalCostMicro;
    final int movementCostMicro;
    if (difference > 0) {
      final costMicro =
          unitCost == null ? balance.avgCostMicro : toMicro(unitCost);
      if (costMicro < 0) throw ArgumentError('التكلفة لا تقبل قيمة سالبة');
      movementCostMicro = (difference * costMicro).round();
      totalMicro += movementCostMicro;
    } else {
      movementCostMicro = countedQuantity == 0
          ? totalMicro
          : (totalMicro * (-difference / balance.quantity)).round();
      totalMicro -= movementCostMicro;
    }
    final avgMicro =
        countedQuantity == 0 ? 0 : divideRounded(totalMicro, countedQuantity);
    await txn.update(
      'inv_stock',
      {
        'quantity': countedQuantity,
        'avg_cost_micro': avgMicro,
        'total_cost_micro': totalMicro,
        'updated_at': stamp,
      },
      where: 'product_id = ?',
      whereArgs: [productId],
    );
    await txn.insert('inv_movements', {
      'product_id': productId,
      'kind': 'adjust',
      'quantity': difference,
      'unit_cost_micro': difference == 0
          ? avgMicro
          : (movementCostMicro / difference.abs()).round(),
      'total_cost_micro': movementCostMicro,
      'source': source,
      'source_id': sourceId,
      'at': stamp,
      'note': note,
    });
    await txn.insert('inv_cost_history', {
      'product_id': productId,
      'quantity': difference,
      'unit_cost_micro': difference == 0
          ? avgMicro
          : (movementCostMicro / difference.abs()).round(),
      'avg_after_micro': avgMicro,
      'qty_after': countedQuantity,
      'source': source,
      'source_id': sourceId,
      'at': stamp,
    });
    return StockCount(
      difference: difference,
      avgCost: fromMicro(avgMicro),
      quantityAfter: countedQuantity,
    );
  }

  // ───────── الوحدات والضمان والاستعلام ─────────

  Future<Map<String, Object?>> unitBySerial(String serial) async {
    final rows = await db.query('inv_units',
        where: 'serial = ?', whereArgs: [serial.trim()], limit: 1);
    if (rows.isEmpty) throw StateError('الوحدة غير موجودة');
    return rows.first;
  }

  /// [query] يبحث بالسيريال أو الماك (بأي فواصل) أو باركود المنتج.
  Future<List<Map<String, Object?>>> units({
    String? productId,
    String? status,
    String? query,
    int limit = 100,
  }) {
    final q = (query ?? '').trim();
    final mac = q.replaceAll(RegExp(r'[:\-. ]'), '');
    final macQuery = RegExp(r'^[0-9A-Fa-f]{4,12}$').hasMatch(mac);
    final where = [
      if (productId != null) 'product_id = ?',
      if (status != null) 'status = ?',
      if (q.isNotEmpty)
        '(instr(serial, ?) > 0 '
            "${macQuery ? "OR instr(replace(mac, ':', ''), ?) > 0 " : ''}"
            'OR product_id IN (SELECT id FROM inv_products WHERE barcode = ?))',
    ];
    return db.query(
      'inv_units',
      where: where.isEmpty ? null : where.join(' AND '),
      whereArgs: [
        if (productId != null) productId,
        if (status != null) status,
        if (q.isNotEmpty) q,
        if (q.isNotEmpty && macQuery) mac.toUpperCase(),
        if (q.isNotEmpty) q,
      ],
      orderBy: 'created_at ASC, id ASC',
      limit: limit,
    );
  }

  /// بداية الضمان ونهايته للوحدة؛ النهاية لا تسبق البداية.
  Future<void> setUnitWarranty({
    required String serial,
    required DateTime start,
    required DateTime end,
  }) =>
      UnitOfWork(db).run((txn) async {
        if (end.isBefore(start)) {
          throw ArgumentError('نهاية الضمان لا تسبق بدايته');
        }
        final changed = await txn.update(
          'inv_units',
          {
            'warranty_start': start.toUtc().toIso8601String(),
            'warranty_end': end.toUtc().toIso8601String(),
            'updated_at': _stamp,
          },
          where: 'serial = ?',
          whereArgs: [serial.trim()],
        );
        if (changed != 1) throw StateError('الوحدة غير موجودة');
      });

  Future<List<Map<String, Object?>>> movements(String productId,
          {int limit = 100}) =>
      db.query('inv_movements',
          where: 'product_id = ?',
          whereArgs: [productId],
          orderBy: 'id ASC',
          limit: limit);

  Future<List<Map<String, Object?>>> costHistory(String productId,
          {int limit = 100}) =>
      db.query('inv_cost_history',
          where: 'product_id = ?',
          whereArgs: [productId],
          orderBy: 'id ASC',
          limit: limit);

  // ───────── داخلي ─────────

  /// المنتج داخل معاملة المستدعي (فاتورة ذرّية).
  Future<Map<String, Object?>> requireProductInTxn(
          UnitOfWorkTxn txn, String productId) =>
      _productRow(txn, productId);

  /// الوحدة المسلسلة داخل معاملة المستدعي.
  Future<Map<String, Object?>> unitBySerialInTxn(
          UnitOfWorkTxn txn, String serial) =>
      _unitRow(txn, serial);

  /// الرصيد الحالي داخل معاملة المستدعي (كمية، متوسط، تكلفة كلية).
  Future<({double quantity, int avgCostMicro, int totalCostMicro})>
      balanceInTxn(UnitOfWorkTxn txn, String productId) =>
          _balance(txn, productId);

  Future<Map<String, Object?>> _productRow(
      UnitOfWorkTxn txn, String productId) async {
    final rows = await txn.query('inv_products',
        where: 'id = ?', whereArgs: [productId], limit: 1);
    if (rows.isEmpty) throw StateError('المنتج غير موجود');
    return rows.first;
  }

  /// عمليات الكمية لا تلمس منتجاً مسلسلاً: رصيده = وحداته المسجلة فقط.
  Future<void> _requireQuantityProduct(
      UnitOfWorkTxn txn, String productId) async {
    final product = await _productRow(txn, productId);
    if (((product['track_serials'] as num?) ?? 0).toInt() != 0) {
      throw StateError('هذا المنتج مسلسل؛ استخدم عمليات الوحدة بالسيريال');
    }
  }

  Future<Map<String, Object?>> _unitRow(
      UnitOfWorkTxn txn, String serial) async {
    final rows = await txn.query('inv_units',
        where: 'serial = ?', whereArgs: [serial.trim()], limit: 1);
    if (rows.isEmpty) throw StateError('الوحدة غير موجودة');
    return rows.first;
  }

  Future<({double quantity, int avgCostMicro, int totalCostMicro})> _balance(
      UnitOfWorkTxn txn, String productId) async {
    var rows = await txn.query('inv_stock',
        where: 'product_id = ?', whereArgs: [productId], limit: 1);
    if (rows.isEmpty) {
      await txn.insert('inv_stock', {
        'product_id': productId,
        'quantity': 0,
        'avg_cost_micro': 0,
        'total_cost_micro': 0,
        'updated_at': _stamp,
      });
      rows = await txn.query('inv_stock',
          where: 'product_id = ?', whereArgs: [productId], limit: 1);
    }
    return (
      quantity: ((rows.first['quantity'] as num?) ?? 0).toDouble(),
      avgCostMicro: ((rows.first['avg_cost_micro'] as num?) ?? 0).toInt(),
      totalCostMicro: ((rows.first['total_cost_micro'] as num?) ?? 0).toInt(),
    );
  }

  /// قسمة عدد صحيح مع تقريب للنصف؛ التقريب الوحيد في الحساب.
  static int divideRounded(int numerator, num denominator) {
    if (denominator == 0) return 0;
    return (numerator / denominator).round();
  }
}

import 'package:sqflite/sqflite.dart';

import '../db/unit_of_work.dart';
import 'inventory_service.dart';

/// مقترحات الجرد: تسجيل الجرد (inventory.count) منفصل عن اعتماد التسوية
/// (inventory.adjust). التسوية الفعلية تمر فقط عبر [decide] داخل معاملة واحدة
/// تتحقق أن المقترح معلّق وأن الرصيد لم يتغيّر منذ تسجيله، ثم تطبّق نفس
/// `countAdjustmentInTxn` المعتمدة (لا منطق مخزني مكرر).
class CountProposalService {
  CountProposalService({required this.db, required DateTime Function() now}) : _now = now;
  final Database db;
  final DateTime Function() _now;

  String get _stamp => _now().toUtc().toIso8601String();

  Future<Map<String, Object?>> propose({
    required String id,
    required String productId,
    required double countedQuantity,
    double? unitCost,
    required String reason,
    required String by,
  }) =>
      UnitOfWork(db).run((txn) async {
        if (countedQuantity < 0) throw ArgumentError('الكمية لا تقبل قيمة سالبة');
        if (reason.trim().isEmpty) throw ArgumentError.value(reason, 'note', 'سبب الجرد إلزامي');
        final existing = await txn.query('inv_count_proposals', where: 'id = ?', whereArgs: [id], limit: 1);
        if (existing.isNotEmpty) return existing.single; // إعادة إرسال نفس العملية: نفس النتيجة بلا تكرار
        final product = await txn.query('inv_products', where: 'id = ?', whereArgs: [productId], limit: 1);
        if (product.isEmpty) throw StateError('الصنف غير موجود');
        if (((product.single['track_serials'] as num?) ?? 0).toInt() == 1) {
          throw StateError('الصنف المسلسل لا يُجرد بالكمية');
        }
        final stock = await txn.query('inv_stock', where: 'product_id = ?', whereArgs: [productId], limit: 1);
        final recorded = stock.isEmpty ? 0.0 : ((stock.single['quantity'] as num?) ?? 0).toDouble();
        await txn.insert('inv_count_proposals', {
          'id': id,
          'product_id': productId,
          'counted_quantity': countedQuantity,
          'recorded_quantity': recorded,
          'unit_cost': unitCost,
          'reason': reason.trim(),
          'status': 'pending',
          'proposed_by': by,
          'proposed_at': _stamp,
        });
        return (await txn.query('inv_count_proposals', where: 'id = ?', whereArgs: [id], limit: 1)).single;
      });

  Future<List<Map<String, Object?>>> list({String? status, int limit = 100}) => db.query(
        'inv_count_proposals',
        where: status == null ? null : 'status = ?',
        whereArgs: status == null ? null : [status],
        orderBy: 'proposed_at DESC, id ASC',
        limit: limit,
      );

  /// اعتماد (يطبّق التسوية) أو رفض. يرجع المقترح بعد القرار.
  Future<Map<String, Object?>> decide({
    required String id,
    required bool approve,
    required String by,
    String note = '',
  }) =>
      UnitOfWork(db).run((txn) async {
        final rows = await txn.query('inv_count_proposals', where: 'id = ?', whereArgs: [id], limit: 1);
        if (rows.isEmpty) throw StateError('مقترح الجرد غير موجود');
        final p = rows.single;
        if (p['status'] != 'pending') throw StateError('تم البتّ في هذا المقترح مسبقاً');
        if (approve) {
          final stock = await txn.query('inv_stock', where: 'product_id = ?', whereArgs: [p['product_id']], limit: 1);
          final now = stock.isEmpty ? 0.0 : ((stock.single['quantity'] as num?) ?? 0).toDouble();
          if ((now - (p['recorded_quantity'] as num).toDouble()).abs() > 1e-9) {
            throw StateError('الرصيد تغيّر منذ تسجيل الجرد؛ ارفض المقترح وأعد الجرد');
          }
          await InventoryService(db: db, now: _now).countAdjustmentInTxn(
            txn,
            productId: '${p['product_id']}',
            countedQuantity: (p['counted_quantity'] as num).toDouble(),
            unitCost: (p['unit_cost'] as num?)?.toDouble(),
            source: 'count_approval',
            sourceId: id,
            note: '${p['reason']}',
          );
        }
        await txn.update(
          'inv_count_proposals',
          {
            'status': approve ? 'approved' : 'rejected',
            'decided_by': by,
            'decided_at': _stamp,
            'decision_note': note.trim(),
          },
          where: 'id = ?',
          whereArgs: [id],
        );
        return (await txn.query('inv_count_proposals', where: 'id = ?', whereArgs: [id], limit: 1)).single;
      });
}

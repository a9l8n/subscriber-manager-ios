import 'package:sqflite/sqflite.dart';

import '../db/unit_of_work.dart';

/// الموردون وعملاء المبيعات (CS6). لا أرصدة مخزنة هنا: ذمم الطرف تُحسب من
/// الفواتير نفسها، فلا يوجد رقم موازٍ يمكن أن ينحرف عنها.
enum PartyKind {
  supplier('inv_suppliers'),
  customer('inv_customers');

  const PartyKind(this.table);
  final String table;
}

class PartyService {
  PartyService({required this.db, DateTime Function()? now})
      : _now = now ?? DateTime.now;

  final Database db;
  final DateTime Function() _now;

  String get _stamp => _now().toUtc().toIso8601String();

  Future<({int total, List<Map<String, Object?>> items})> list(
    PartyKind kind, {
    String query = '',
    bool includeInactive = false,
    int limit = 50,
    int offset = 0,
  }) async {
    final term = query.trim();
    final clauses = [
      if (!includeInactive) 'active = 1',
      if (term.isNotEmpty) '(name LIKE ? OR phone LIKE ?)',
    ];
    final where = clauses.isEmpty ? null : clauses.join(' AND ');
    final args = term.isEmpty ? null : <Object?>['%$term%', '%$term%'];
    final count = await db.rawQuery(
        'SELECT COUNT(*) AS n FROM ${kind.table}'
        '${where == null ? '' : ' WHERE $where'}',
        args);
    final items = await db.query(kind.table,
        where: where,
        whereArgs: args,
        orderBy: 'name ASC, id ASC',
        limit: limit,
        offset: offset);
    return (total: ((count.first['n'] as num?) ?? 0).toInt(), items: items);
  }

  /// المعرّف يأتي من المستدعي (حتمي من مفتاح التكرار): الإعادة لا تكرر الصف.
  Future<Map<String, Object?>> create(
    PartyKind kind, {
    required String id,
    required String name,
    String? phone,
    String? note,
  }) =>
      UnitOfWork(db).run((txn) async {
        final partyName = name.trim();
        if (id.trim().isEmpty) throw ArgumentError('المعرّف مطلوب');
        if (partyName.isEmpty) throw ArgumentError('الاسم مطلوب');
        final existing = await txn.query(kind.table,
            where: 'id = ?', whereArgs: [id], limit: 1);
        if (existing.isNotEmpty) {
          if ('${existing.first['name']}' == partyName) return existing.first;
          throw StateError('المعرّف مستخدم لطرف آخر');
        }
        final stamp = _stamp;
        await txn.insert(kind.table, {
          'id': id,
          'name': partyName,
          'phone': phone?.trim(),
          'note': note,
          'active': 1,
          'revision': 0,
          'created_at': stamp,
          'updated_at': stamp,
        });
        return (await txn.query(kind.table,
                where: 'id = ?', whereArgs: [id], limit: 1))
            .first;
      });

  /// تعديل بقفل إصدار. لا يوجد حذف: الطرف المرتبط بفواتير يُعطَّل فقط.
  Future<Map<String, Object?>> update(
    PartyKind kind,
    String id, {
    required int expectedRevision,
    String? name,
    String? phone,
    String? note,
    bool? active,
  }) =>
      UnitOfWork(db).run((txn) async {
        if (name != null && name.trim().isEmpty) {
          throw ArgumentError('الاسم مطلوب');
        }
        final rows = await txn.query(kind.table,
            where: 'id = ?', whereArgs: [id], limit: 1);
        if (rows.isEmpty) throw StateError('الطرف غير موجود');
        final revision = (rows.first['revision'] as num?)?.toInt() ?? 0;
        if (revision != expectedRevision) throw StateError('stale_revision');
        await txn.update(
          kind.table,
          {
            if (name != null) 'name': name.trim(),
            if (phone != null) 'phone': phone.trim(),
            if (note != null) 'note': note,
            if (active != null) 'active': active ? 1 : 0,
            'revision': revision + 1,
            'updated_at': _stamp,
          },
          where: 'id = ? AND revision = ?',
          whereArgs: [id, revision],
        );
        return (await txn.query(kind.table,
                where: 'id = ?', whereArgs: [id], limit: 1))
            .first;
      });
}

import 'package:sqflite/sqflite.dart';

import '../db/database_scheduler.dart';

/// جلسة قراءة متسقة عبر جداول مترابطة.
///
/// - كل الاستعلامات داخل معاملة واحدة، فترى نفس اللقطة حتى لو كتب محرك آخر.
/// - لا تكشف أي عملية كتابة: المستودعات لا تستطيع تعديل شيء عبر هذا النوع.
/// - تُفتح بمعاملة **deferred** صريحة (`BEGIN` وليس `BEGIN IMMEDIATE`) حتى لا
///   تحجز قفل الكتابة في WAL. ملاحظة M2: `Database.transaction()` في sqflite
///   يبدأ بـ`BEGIN IMMEDIATE` (لوحظ فعلياً)، ولهذا لا يُستعمل لجلسات القراءة.
/// - لا تكتب على نفس الاتصال أثناء الجلسة، ولا تفتح جلسة داخل جلسة.
/// - الجلسة قصيرة: لا تُمسك أثناء طلب شبكة أو انتظار طويل.
class ReadSession {
  ReadSession._(this._db);

  /// للاستعمال داخل معاملة قائمة (مثل تحقق الاستيراد) — لا يفتح معاملة جديدة.
  ReadSession.inExecutor(this._db);

  final DatabaseExecutor _db;

  static Future<T> run<T>(
    Database db,
    Future<T> Function(ReadSession session) action,
  ) =>
      DatabaseScheduler.onConnection(db, () async {
        await db.execute('BEGIN');
        try {
          final result = await action(ReadSession._(db));
          await db.execute('COMMIT');
          return result;
        } catch (_) {
          try {
            await db.execute('ROLLBACK');
          } catch (_) {}
          rethrow;
        }
      });

  Future<List<Map<String, Object?>>> query(
    String table, {
    String? where,
    List<Object?>? whereArgs,
    String? orderBy,
    int? limit,
    int? offset,
  }) =>
      _db.query(
        table,
        where: where,
        whereArgs: whereArgs,
        orderBy: orderBy,
        limit: limit,
        offset: offset,
      );

  Future<List<Map<String, Object?>>> rawQuery(String sql,
          [List<Object?>? args]) =>
      _db.rawQuery(sql, args);

  Future<Map<String, Object?>?> first(
    String table, {
    String? where,
    List<Object?>? whereArgs,
    String? orderBy,
  }) async {
    final rows = await query(table,
        where: where, whereArgs: whereArgs, orderBy: orderBy, limit: 1);
    return rows.isEmpty ? null : rows.first;
  }

  Future<int> count(String table, {String? where, List<Object?>? whereArgs}) async {
    final rows = await _db.rawQuery(
      'SELECT COUNT(*) AS n FROM $table${where == null ? '' : ' WHERE $where'}',
      whereArgs,
    );
    return ((rows.first['n'] as num?) ?? 0).toInt();
  }
}

import 'package:sqflite/sqflite.dart';

/// عملية بنفس المعرّف مسجّلة مسبقاً: لا يُعاد تنفيذها ولا يُكتب شيء جديد.
class DuplicateOperationException implements Exception {
  final String opId;
  const DuplicateOperationException(this.opId);
  @override
  String toString() => 'DuplicateOperationException($opId)';
}

/// معاملة كتابة واحدة قصيرة. التزامن تديره SQLite، والمفتاح الفريد في
/// `operations` يمنع تكرار نفس العملية بين محركين.
///
/// لا إعادة محاولة تلقائية هنا: العملية الخارجية الغامضة لا تُعاد أبداً،
/// وإعادة المحاولة قرار المستدعي بعد معرفة النتيجة.
class UnitOfWork {
  UnitOfWork(this._db);

  final Database _db;

  Future<T> run<T>(Future<T> Function(UnitOfWorkTxn txn) work) =>
      _db.transaction((txn) async => work(UnitOfWorkTxn(txn)));
}

class UnitOfWorkTxn {
  UnitOfWorkTxn(this.raw);

  final Transaction raw;

  Future<void> execute(String sql, [List<Object?>? args]) =>
      raw.execute(sql, args);

  Future<int> insert(String table, Map<String, Object?> values,
          {ConflictAlgorithm? conflictAlgorithm}) =>
      raw.insert(table, values, conflictAlgorithm: conflictAlgorithm);

  Future<int> update(String table, Map<String, Object?> values,
          {String? where, List<Object?>? whereArgs}) =>
      raw.update(table, values, where: where, whereArgs: whereArgs);

  Future<int> delete(String table, {String? where, List<Object?>? whereArgs}) =>
      raw.delete(table, where: where, whereArgs: whereArgs);

  Future<List<Map<String, Object?>>> query(String table,
          {String? where,
          List<Object?>? whereArgs,
          String? orderBy,
          int? limit}) =>
      raw.query(table,
          where: where,
          whereArgs: whereArgs,
          orderBy: orderBy,
          limit: limit);

  Future<List<Map<String, Object?>>> rawQuery(String sql,
          [List<Object?>? args]) =>
      raw.rawQuery(sql, args);

  /// يحجز معرّف العملية قبل أي كتابة مالية. المفتاح الأساسي هو الحارس:
  /// إدراج ثانٍ لنفس المعرّف يفشل ويُحوَّل إلى [DuplicateOperationException].
  Future<void> claimOperation({
    required String opId,
    required String kind,
    required String payloadHash,
    String source = 'foreground',
    String? subjectId,
    double? amount,
  }) async {
    try {
      await raw.insert(
        'operations',
        {
          'op_id': opId,
          'kind': kind,
          'status': 'pending',
          'source': source,
          'subject_id': subjectId,
          'amount': amount,
          'payload_hash': payloadHash,
          'created_at': DateTime.now().toUtc().toIso8601String(),
        },
        conflictAlgorithm: ConflictAlgorithm.abort,
      );
    } on DatabaseException catch (error) {
      if (error.isUniqueConstraintError()) {
        throw DuplicateOperationException(opId);
      }
      rethrow;
    }
  }

  Future<void> completeOperation(String opId, {String? resultJson}) async {
    await raw.update(
      'operations',
      {
        'status': 'committed',
        'result_json': resultJson,
        'committed_at': DateTime.now().toUtc().toIso8601String(),
      },
      where: 'op_id = ?',
      whereArgs: [opId],
    );
  }

  Future<void> failOperation(String opId, String error) async {
    await raw.update(
      'operations',
      {'status': 'failed', 'error': error},
      where: 'op_id = ?',
      whereArgs: [opId],
    );
  }

  Future<Map<String, Object?>?> operation(String opId) async {
    final rows = await raw.query('operations',
        where: 'op_id = ?', whereArgs: [opId], limit: 1);
    return rows.isEmpty ? null : rows.first;
  }
}

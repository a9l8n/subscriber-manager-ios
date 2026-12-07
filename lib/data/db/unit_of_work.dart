import 'dart:async';
import 'dart:math' as math;

import 'package:sqflite/sqflite.dart';

import 'database_scheduler.dart';

/// عملية بنفس المعرّف مسجّلة مسبقاً: لا يُعاد تنفيذها ولا يُكتب شيء جديد.
class DuplicateOperationException implements Exception {
  final String opId;
  const DuplicateOperationException(this.opId);
  @override
  String toString() => 'DuplicateOperationException($opId)';
}

/// معاملة كتابة واحدة قصيرة.
///
/// - `run`: معاملة واحدة بلا إعادة محاولة (للعمليات الخارجية والقرارات الحساسة).
/// - `runLocal`: إعادة محاولة محدودة عند `SQLITE_BUSY` فقط، وللعمليات المحلية
///   القابلة للتكرار بأمان (معرّف عملية/idempotent). لا تُستعمل أبداً حول طلب
///   خارجي أو نتيجة غامضة.
class UnitOfWork {
  UnitOfWork(this._db);

  final Database _db;

  static const int defaultBusyRetries = 3;

  Future<T> run<T>(Future<T> Function(UnitOfWorkTxn txn) work) =>
      DatabaseScheduler.writeTransaction(
        _db,
        () => _db.transaction((txn) async => work(UnitOfWorkTxn(txn))),
      );

  /// إعادة محاولة محدودة عند انشغال القاعدة فقط، بتراجع أسي + jitter.
  /// المستدعي يضمن أن [work] آمن التكرار (مثلاً يحجز `op_id` فريداً).
  Future<T> runLocal<T>(
    Future<T> Function(UnitOfWorkTxn txn) work, {
    int maxBusyRetries = defaultBusyRetries,
    void Function(int attempt, Object error)? onBusyRetry,
  }) async {
    var attempt = 0;
    while (true) {
      try {
        return await run(work);
      } on DatabaseException catch (error) {
        if (!isBusyError(error) || attempt >= maxBusyRetries) rethrow;
        attempt++;
        onBusyRetry?.call(attempt, error);
        final backoff = 50 * (1 << (attempt - 1)) + math.Random().nextInt(40);
        await Future<void>.delayed(Duration(milliseconds: backoff));
      }
    }
  }

  /// SQLITE_BUSY / database is locked فقط.
  static bool isBusyError(Object error) =>
      error is DatabaseException &&
      (error.getResultCode() == 5 ||
          '${error}'.toLowerCase().contains('database is locked') ||
          '${error}'.toLowerCase().contains('sqlite_busy'));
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
    String? intentJson,
    String? businessKey,
  }) async {
    final stamp = DateTime.now().toUtc().toIso8601String();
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
          'intent_hash': payloadHash,
          'intent_json': intentJson,
          'business_key': businessKey,
          'attempts': 0,
          'created_at': stamp,
          'updated_at': stamp,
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

  /// الانتقال pending → committed فقط. صفر صفوف = لقطة قديمة أو حالة غير مسموحة.
  Future<void> completeOperation(String opId, {String? resultJson}) async {
    final stamp = DateTime.now().toUtc().toIso8601String();
    final changed = await raw.update(
      'operations',
      {
        'status': 'committed',
        'result_json': resultJson,
        'committed_at': stamp,
        'updated_at': stamp,
      },
      where: "op_id = ? AND status = 'pending'",
      whereArgs: [opId],
    );
    if (changed != 1) {
      throw StateError('لا يمكن إكمال العملية $opId من حالتها الحالية');
    }
  }

  /// pending أو needs_review → failed (قرار صريح فقط).
  Future<void> failOperation(String opId, String error) async {
    final changed = await raw.update(
      'operations',
      {'status': 'failed', 'error': error, 'updated_at': DateTime.now().toUtc().toIso8601String()},
      where: "op_id = ? AND status IN ('pending','needs_review')",
      whereArgs: [opId],
    );
    if (changed != 1) {
      throw StateError('لا يمكن إفشال العملية $opId من حالتها الحالية');
    }
  }

  /// نتيجة خارجية غامضة: لا تُعاد المحاولة تلقائياً أبداً.
  Future<void> markOperationNeedsReview(String opId, String reason) async {
    final changed = await raw.update(
      'operations',
      {
        'status': 'needs_review',
        'needs_review_reason': reason,
        'updated_at': DateTime.now().toUtc().toIso8601String(),
      },
      where: "op_id = ? AND status = 'pending'",
      whereArgs: [opId],
    );
    if (changed != 1) {
      throw StateError('لا يمكن تحويل العملية $opId للمراجعة من حالتها الحالية');
    }
  }

  /// سجل أحداث دائم: يُكتب داخل المعاملة أو بمعاملة مستقلة بعد التراجع.
  Future<void> appendOperationEvent(
    String opId,
    String event, {
    String? detailJson,
    DateTime? at,
  }) async {
    await raw.insert('operation_events', {
      'op_id': opId,
      'event': event,
      'detail_json': detailJson,
      'at': (at ?? DateTime.now()).toUtc().toIso8601String(),
    });
  }

  Future<Map<String, Object?>?> operation(String opId) async {
    final rows = await raw.query('operations',
        where: 'op_id = ?', whereArgs: [opId], limit: 1);
    return rows.isEmpty ? null : rows.first;
  }
}

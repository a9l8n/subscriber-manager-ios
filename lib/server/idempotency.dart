import 'package:sqflite/sqflite.dart';

import 'clock.dart';

/// نتيجة تنفيذ عملية متغيرة عبر مفتاح تكرار رسمي.
class IdempotentResult {
  const IdempotentResult({
    required this.status,
    required this.dataJson,
    required this.replayed,
  });

  final int status;
  final String dataJson;

  /// true = أُعيدت استجابة محفوظة ولم يُنفَّذ العمل ثانية.
  final bool replayed;
}

/// مفتاح تكرار أُعيد استخدامه بحمولة مختلفة: لا يُنفَّذ ولا يُعاد الرد القديم.
class IdempotencyConflictException implements Exception {
  const IdempotencyConflictException();
  @override
  String toString() => 'IdempotencyConflictException';
}

/// طلب مماثل ما زال قيد التنفيذ: العميل ينتظر ويعيد المحاولة، لا يُنفَّذ مرة ثانية.
class IdempotencyInProgressException implements Exception {
  const IdempotencyInProgressException();
  @override
  String toString() => 'IdempotencyInProgressException';
}

/// مخزن مفاتيح التكرار.
///
/// - المفتاح فريد لكل جهاز: `(device_id, idem_key)`.
/// - نفس المفتاح بنفس البصمة: يُعاد الرد المحفوظ.
/// - نفس المفتاح ببصمة مختلفة: يُرفض (لا تنفيذ ولا إعادة رد قديم).
/// - طلب متزامن ثانٍ أثناء التنفيذ: يُرفض بانتظار، لا ينفّذ.
/// - صف عالق (انهيار بين التنفيذ والحفظ) يمكن استصلاحه بعد مهلة. العمليات
///   المالية نفسها محمية بمفتاح العملية الدائم، فالاستصلاح لا يكرر أثراً مالياً.
class IdempotencyStore {
  IdempotencyStore(
    this._db, {
    Clock? clock,
    this.reclaimAfter = const Duration(minutes: 10),
  }) : _clock = clock ?? systemClock;

  final DatabaseExecutor _db;
  final Clock _clock;
  final Duration reclaimAfter;

  Future<IdempotentResult> run({
    required String deviceId,
    required String key,
    required String endpoint,
    required String requestHash,
    required Future<IdempotentResult> Function() action,
  }) async {
    final claimed = await _claim(
      deviceId: deviceId,
      key: key,
      endpoint: endpoint,
      requestHash: requestHash,
    );
    if (!claimed) return _resolveExisting(deviceId, key, requestHash);

    try {
      final result = await action();
      await _db.update(
        'api_idempotency',
        {
          'state': 'completed',
          'response_status': result.status,
          'response_json': result.dataJson,
          'completed_at': isoStamp(_clock()),
        },
        where: 'device_id = ? AND idem_key = ? AND state = ?',
        whereArgs: [deviceId, key, 'in_progress'],
      );
      return IdempotentResult(
          status: result.status, dataJson: result.dataJson, replayed: false);
    } catch (_) {
      // فشل التنفيذ: يُحرَّر المفتاح كي يستطيع العميل إعادة المحاولة.
      await _db.delete(
        'api_idempotency',
        where:
            'device_id = ? AND idem_key = ? AND state = ? AND request_hash = ?',
        whereArgs: [deviceId, key, 'in_progress', requestHash],
      );
      rethrow;
    }
  }

  Future<IdempotentResult> _resolveExisting(
      String deviceId, String key, String requestHash) async {
    final rows = await _db.query(
      'api_idempotency',
      where: 'device_id = ? AND idem_key = ?',
      whereArgs: [deviceId, key],
      limit: 1,
    );
    if (rows.isEmpty) {
      // حُرِّر بينما كنا ننتظر: نعيد المحاولة مرة واحدة بتنفيذ جديد.
      throw const IdempotencyInProgressException();
    }
    final row = rows.first;
    if ('${row['request_hash']}' != requestHash) {
      throw const IdempotencyConflictException();
    }
    if ('${row['state']}' == 'completed') {
      return IdempotentResult(
        status: (row['response_status'] as num?)?.toInt() ?? 200,
        dataJson: '${row['response_json'] ?? 'null'}',
        replayed: true,
      );
    }
    throw const IdempotencyInProgressException();
  }

  /// يحجز المفتاح. true = احتُجز الآن، false = موجود.
  Future<bool> _claim({
    required String deviceId,
    required String key,
    required String endpoint,
    required String requestHash,
  }) async {
    final now = _clock();
    try {
      await _db.insert('api_idempotency', {
        'device_id': deviceId,
        'idem_key': key,
        'endpoint': endpoint,
        'request_hash': requestHash,
        'state': 'in_progress',
        'created_at': isoStamp(now),
      });
      return true;
    } on DatabaseException catch (error) {
      if (!error.isUniqueConstraintError()) rethrow;
    }

    // صف موجود: إن كان عالقاً (in_progress أقدم من المهلة) نستصلحه بمقارنة
    // وتبديل ذرية، وإلا نتركه للمسار العادي.
    final staleBefore = isoStamp(now.subtract(reclaimAfter));
    final changed = await _db.update(
      'api_idempotency',
      {
        'endpoint': endpoint,
        'request_hash': requestHash,
        'created_at': isoStamp(now),
      },
      where:
          'device_id = ? AND idem_key = ? AND state = ? AND created_at < ?',
      whereArgs: [deviceId, key, 'in_progress', staleBefore],
    );
    return changed == 1;
  }

  Future<Map<String, Object?>?> lookup(String deviceId, String key) async {
    final rows = await _db.query(
      'api_idempotency',
      where: 'device_id = ? AND idem_key = ?',
      whereArgs: [deviceId, key],
      limit: 1,
    );
    return rows.isEmpty ? null : rows.first;
  }
}

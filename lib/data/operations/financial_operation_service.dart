import 'dart:async';
import 'dart:convert';

import 'package:sqflite/sqflite.dart';

import '../access/read_session.dart';
import '../db/unit_of_work.dart';
import '../import/secret_scrubber.dart';
import '../repositories/operation_repository.dart';
import '../write/financial_write_session.dart';
import 'operation_payload.dart';

enum OperationState { pending, committed, failed, needsReview }

class OperationRequest {
  OperationRequest({
    required this.opId,
    required this.kind,
    this.subjectId,
    this.amount,
    this.businessKey,
    Map<String, dynamic> payload = const {},
  }) : payload = {
          ...payload,
          'kind': kind,
          if (subjectId != null) 'subjectId': subjectId,
          if (amount != null) 'amount': amount,
        };

  final String opId;
  final String kind;
  final String? subjectId;
  final double? amount;

  /// مرجع العملية التجارية (حدث/فاتورة/مرجع خارجي). إن وُجد يمنع تسجيل نفس
  /// العملية بمعرّفين مختلفين. null = لا حكم دلالي (دفعتان منفصلتان مسموحتان).
  final String? businessKey;
  final Map<String, dynamic> payload;
}

class OperationOutcome {
  const OperationOutcome({
    required this.opId,
    required this.state,
    this.result,
    this.replayed = false,
    this.newlyClaimed = false,
    this.needsReviewReason,
  });

  final String opId;
  final OperationState state;
  final Map<String, dynamic>? result;
  final bool replayed;
  final bool newlyClaimed;
  final String? needsReviewReason;
}

class ExternalRequest {
  const ExternalRequest({
    required this.opId,
    required this.kind,
    required this.payload,
  });
  final String opId;
  final String kind;
  final Map<String, dynamic> payload;
}

/// الواجهة الخارجية تُحاكى في الاختبارات فقط؛ لا شبكة حقيقية.
abstract class ExternalGateway {
  Future<Map<String, dynamic>> send(ExternalRequest request);
}

/// النتيجة الخارجية غامضة (مهلة/انقطاع بعد الإرسال): لا إعادة محاولة تلقائية.
class AmbiguousExternalResult implements Exception {
  final String message;
  const AmbiguousExternalResult(this.message);
  @override
  String toString() => 'AmbiguousExternalResult($message)';
}

/// رفض خارجي مؤكد قبل/بدون تنفيذ مالي.
class ExternalRejected implements Exception {
  final String message;
  const ExternalRejected(this.message);
  @override
  String toString() => 'ExternalRejected($message)';
}

/// معرّف العملية موجود مسبقاً في سجل تاريخي مستورد.
class HistoricalOperationConflict implements Exception {
  final String opId;
  const HistoricalOperationConflict(this.opId);
  @override
  String toString() => 'HistoricalOperationConflict($opId)';
}

/// نفس العملية التجارية بمعرّف عملية آخر.
class SemanticDuplicateException implements Exception {
  final String businessKey;
  final String existingOpId;
  const SemanticDuplicateException(this.businessKey, this.existingOpId);
  @override
  String toString() =>
      'SemanticDuplicateException($businessKey → $existingOpId)';
}

/// تعذّر ضمان التدقيق الدائم (تخزين معطوب): نتوقف بدل نجاح غير موثّق.
class DegradedStorageException implements Exception {
  final String message;
  final Object? cause;
  const DegradedStorageException(this.message, {this.cause});
  @override
  String toString() =>
      'DegradedStorageException($message${cause == null ? '' : ' · ${cause.runtimeType}'})';
}

class OperationPayloadConflict implements Exception {
  final String opId;
  final String existingHash;
  final String incomingHash;
  const OperationPayloadConflict(
      this.opId, this.existingHash, this.incomingHash);
  @override
  String toString() =>
      'OperationPayloadConflict($opId: $existingHash != $incomingHash)';
}

class PendingOperation {
  const PendingOperation({
    required this.opId,
    required this.kind,
    required this.intentJson,
    required this.createdAt,
  });
  final String opId;
  final String kind;
  final String? intentJson;
  final String createdAt;
}

/// إدارة العمليات المالية الدائمة: معرّف ثابت، منع تكرار، دورة حياة صريحة،
/// ونوايا محفوظة قبل أي طلب خارجي.
///
/// - كل تغيير مالي داخل `UnitOfWork` واحدة (ذرّي).
/// - الطلب الخارجي (المحاكى) لا يُنفَّذ إطلاقاً داخل معاملة قاعدة بيانات.
/// - لا إعادة محاولة تلقائية لنتيجة خارجية غامضة.
class FinancialOperationService {
  FinancialOperationService({
    required this.db,
    this.gateway,
    DateTime Function()? now,
  }) : _now = now ?? DateTime.now;

  final Database db;
  final ExternalGateway? gateway;
  final DateTime Function() _now;

  bool _degraded = false;
  String? _degradedReason;

  /// صار التخزين غير موثوق (فشل تدقيق دائم): لا عمليات جديدة حتى إصلاحه.
  bool get degraded => _degraded;
  String? get degradedReason => _degradedReason;

  String get _stamp => _now().toUtc().toIso8601String();

  Map<String, dynamic> _sanitized(Map<String, dynamic> payload) =>
      Map<String, dynamic>.from(SecretScrubber.scrub(payload) as Map);

  Future<String> _hashOf(OperationRequest request) => OperationPayload.hash({
        ..._sanitized(request.payload),
        if (request.businessKey != null) 'businessKey': request.businessKey,
      });

  void _ensureNotDegraded() {
    if (_degraded) {
      throw DegradedStorageException(
          'التخزين غير موثوق (${_degradedReason ?? 'فشل تدقيق سابق'})؛ أصلحه قبل أي عملية');
    }
  }

  static OperationState _stateOf(String value) => switch (value) {
        'pending' => OperationState.pending,
        'committed' => OperationState.committed,
        'failed' => OperationState.failed,
        'needs_review' => OperationState.needsReview,
        _ => throw StateError('حالة عملية غير معروفة: $value'),
      };

  Future<Map<String, dynamic>?> _readOperation(String opId) =>
      ReadSession.run(db, (session) async {
        final row = await const OperationRepository().byId(session, opId);
        return row?.values;
      });

  /// لا يبتلع فشل التدقيق: يعلّم التخزين معطوباً ويرفع خطأً صريحاً.
  Future<void> _appendEvent(String opId, String event,
      {Map<String, Object?>? detail}) async {
    try {
      await UnitOfWork(db).run((txn) async {
        await txn.appendOperationEvent(opId, event,
            detailJson: detail == null ? null : jsonEncode(detail));
      });
    } catch (error) {
      _degraded = true;
      _degradedReason = '${error.runtimeType}';
      throw DegradedStorageException(
          'تعذّر تسجيل حدث العملية ($event) بشكل دائم', cause: error);
    }
  }

  Future<void> _recordConflict(
      OperationRequest request, Map<String, Object?> existing, String hash) async {
    final existingPayload = existing['intent_json'] ?? '';
    await UnitOfWork(db).run((txn) async {
      await txn.insert('operation_conflicts', {
        'op_id': request.opId,
        'kind': request.kind,
        'local_json': jsonEncode({
          'hash': hash,
          'payload': _sanitized(request.payload),
        }),
        'remote_json': jsonEncode({
          'hash': existing['payload_hash'],
          'payload': existingPayload,
        }),
        'reason': 'same_op_id_different_payload',
        'status': 'open',
        'created_at': _stamp,
      });
      await txn.appendOperationEvent(request.opId, 'conflict',
          detailJson: jsonEncode({
            'incoming': hash,
            'existing': existing['payload_hash'],
          }));
    });
  }

  Future<OperationOutcome> _handleDuplicate(
      OperationRequest request, String hash) async {
    final existing = await _readOperation(request.opId);
    if (existing == null) {
      throw StateError(
          'العملية ${request.opId} غير موجودة بعد تعارض إدراجها؛ لا يُعاد أي أثر مالي');
    }
    if ('${existing['payload_hash']}' != hash) {
      await _recordConflict(request, existing, hash);
      throw OperationPayloadConflict(
          request.opId, '${existing['payload_hash']}', hash);
    }
    await _appendEvent(request.opId, 'replayed');
    final resultJson = existing['result_json'];
    return OperationOutcome(
      opId: request.opId,
      state: _stateOf('${existing['status']}'),
      result: resultJson == null
          ? null
          : Map<String, dynamic>.from(jsonDecode('$resultJson') as Map),
      replayed: true,
      needsReviewReason: existing['needs_review_reason']?.toString(),
    );
  }

  Future<void> _recordFailure(String opId, Object error) async {
    try {
      await _appendEvent(opId, 'failed',
          detail: {'error': '${error.runtimeType}'});
    } on DegradedStorageException {
      throw DegradedStorageException(
          'فشل الحفظ وفشل تسجيل الحدث الدائم', cause: error);
    }
  }

  /// عملية محلية بالكامل: حجز + آثار مالية + إكمال في معاملة واحدة.
  Future<OperationOutcome> executeLocal(
    OperationRequest request,
    Future<Map<String, dynamic>> Function(FinancialWriteSession session) effects,
  ) async {
    _ensureNotDegraded();
    final hash = await _hashOf(request);
    try {
      late OperationOutcome outcome;
      await UnitOfWork(db).run((txn) async {
        await _claim(txn, request, hash);
        await txn.appendOperationEvent(request.opId, 'claimed');
        await _assertNoHistoricalOp(txn, request.opId);
        final result = await effects(FinancialWriteSession(txn));
        await txn.completeOperation(request.opId,
            resultJson: jsonEncode(result));
        await txn.appendOperationEvent(request.opId, 'committed');
        outcome = OperationOutcome(
          opId: request.opId,
          state: OperationState.committed,
          result: result,
          newlyClaimed: true,
        );
      });
      return outcome;
    } on DuplicateOperationException {
      return _handleDuplicate(request, hash);
    } on HistoricalOperationConflict {
      await _recordHistoricalConflict(request, hash);
      rethrow;
    } on SemanticDuplicateException catch (error) {
      await _recordSemanticConflict(request, error);
      rethrow;
    } catch (error) {
      await _recordFailure(request.opId, error);
      rethrow;
    }
  }

  /// يحجز النية ويحفظ الحمولة المنقّاة **قبل** أي طلب خارجي.
  Future<OperationOutcome> beginExternal(OperationRequest request) async {
    _ensureNotDegraded();
    final hash = await _hashOf(request);
    try {
      late OperationOutcome outcome;
      await UnitOfWork(db).run((txn) async {
        await _claim(txn, request, hash, source: 'external');
        await txn.appendOperationEvent(request.opId, 'claimed');
        await _assertNoHistoricalOp(txn, request.opId);
        outcome = OperationOutcome(
          opId: request.opId,
          state: OperationState.pending,
          newlyClaimed: true,
        );
      });
      return outcome;
    } on DuplicateOperationException {
      return _handleDuplicate(request, hash);
    } on HistoricalOperationConflict {
      await _recordHistoricalConflict(request, hash);
      rethrow;
    } on SemanticDuplicateException catch (error) {
      await _recordSemanticConflict(request, error);
      rethrow;
    }
  }

  /// حجز العملية مع منع إعادة استعمال مفتاح تجاري.
  Future<void> _claim(
    UnitOfWorkTxn txn,
    OperationRequest request,
    String hash, {
    String source = 'foreground',
  }) async {
    final businessKey = request.businessKey?.trim();
    final hasKey = businessKey != null && businessKey.isNotEmpty;
    if (hasKey) {
      final rows = await txn.rawQuery(
          'SELECT op_id FROM operations WHERE business_key = ? LIMIT 1',
          [businessKey]);
      if (rows.isNotEmpty && '${rows.first['op_id']}' != request.opId) {
        throw SemanticDuplicateException(businessKey, '${rows.first['op_id']}');
      }
    }
    try {
      await txn.claimOperation(
        opId: request.opId,
        kind: request.kind,
        payloadHash: hash,
        source: source,
        subjectId: request.subjectId,
        amount: request.amount,
        intentJson: jsonEncode(_sanitized(request.payload)),
        businessKey: hasKey ? businessKey : null,
      );
    } on DatabaseException catch (error) {
      if (error.isUniqueConstraintError() && hasKey) {
        final rows = await txn.rawQuery(
            'SELECT op_id FROM operations WHERE business_key = ? LIMIT 1',
            [businessKey]);
        if (rows.isNotEmpty) {
          throw SemanticDuplicateException(
              businessKey, '${rows.first['op_id']}');
        }
      }
      rethrow;
    }
  }

  Future<void> _recordSemanticConflict(
      OperationRequest request, SemanticDuplicateException error) async {
    try {
      await UnitOfWork(db).run((txn) async {
        await txn.insert('operation_conflicts', {
          'op_id': request.opId,
          'kind': request.kind,
          'local_json': jsonEncode({
            'payload': _sanitized(request.payload),
            'businessKey': request.businessKey,
          }),
          'remote_json': jsonEncode({'existingOpId': error.existingOpId}),
          'reason': 'semantic_duplicate_business_key',
          'status': 'open',
          'created_at': _stamp,
        });
        await txn.appendOperationEvent(request.opId, 'conflict',
            detailJson: jsonEncode({'reason': 'semantic_duplicate'}));
      });
    } catch (recordError) {
      _degraded = true;
      _degradedReason = '${recordError.runtimeType}';
      throw DegradedStorageException(
          'تعذّر تسجيل تعارض العملية الدلالي', cause: recordError);
    }
  }

  /// مرشحون لنفس الأثر المالي (تحذير فقط، لا يمنع دفعتين مشروعتين).
  /// نافذة حول وقت التسجيل الفعلي؛ لا تُستعمل لقرار صحة مالي.
  Future<List<String>> potentialDuplicateOperationIds(
    OperationRequest request, {
    Duration window = const Duration(minutes: 5),
  }) async {
    final at = _now().toUtc();
    return ReadSession.run(db, (session) async {
      final rows = await session.query(
        'operations',
        where:
            "status = 'committed' AND kind = ? AND subject_id = ? AND amount = ? AND created_at BETWEEN ? AND ?",
        whereArgs: [
          request.kind,
          request.subjectId,
          request.amount,
          at.subtract(window).toIso8601String(),
          at.add(window).toIso8601String(),
        ],
        orderBy: 'created_at ASC',
      );
      return [for (final row in rows) '${row['op_id']}'];
    });
  }

  /// يمنع أي عملية جديدة من إعادة استخدام معرّف موجود في السجل التاريخي.
  Future<void> _assertNoHistoricalOp(UnitOfWorkTxn txn, String opId) async {
    final rows = await txn.rawQuery(
        'SELECT row_uid FROM transactions WHERE op_id = ? LIMIT 1', [opId]);
    if (rows.isNotEmpty) throw HistoricalOperationConflict(opId);
  }

  Future<void> _recordHistoricalConflict(
      OperationRequest request, String hash) async {
    final existing = await ReadSession.run(
      db,
      (session) => session.first('transactions',
          where: 'op_id = ?', whereArgs: [request.opId]),
    );
    await UnitOfWork(db).run((txn) async {
      await txn.insert('operation_conflicts', {
        'op_id': request.opId,
        'kind': request.kind,
        'local_json': jsonEncode({
          'hash': hash,
          'payload': _sanitized(request.payload),
        }),
        'remote_json': jsonEncode({
          'legacyRow': existing?['raw_json'] ?? '',
        }),
        'reason': 'op_id_exists_in_legacy_records',
        'status': 'open',
        'created_at': _stamp,
      });
      await txn.appendOperationEvent(request.opId, 'conflict',
          detailJson: jsonEncode({'reason': 'historical_op_id'}));
    });
  }

  /// ينفّذ الطلب الخارجي (المحاكى) خارج أي معاملة، ثم يثبّت النتيجة والآثار
  /// المالية في معاملة واحدة. لا يعيد الإرسال إذا كانت النية موجودة مسبقاً.
  Future<OperationOutcome> executeExternal(
    OperationRequest request, {
    required Future<Map<String, dynamic>> Function(FinancialWriteSession session)
        commit,
  }) async {
    final begun = await beginExternal(request);
    if (!begun.newlyClaimed) return begun; // نية سابقة: لا إرسال تلقائي أبداً
    final sender = gateway;
    if (sender == null) {
      await _markNeedsReview(request.opId, 'no_gateway');
      return OperationOutcome(
        opId: request.opId,
        state: OperationState.needsReview,
        needsReviewReason: 'no_gateway',
      );
    }

    Map<String, dynamic> external;
    try {
      external = await sender.send(ExternalRequest(
        opId: request.opId,
        kind: request.kind,
        payload: _sanitized(request.payload),
      ));
    } on ExternalRejected catch (error) {
      await _fail(request.opId, '${error.runtimeType}');
      rethrow;
    } catch (error) {
      // مهلة/انقطاع/أي استثناء غير حاسم = نتيجة غامضة: للمراجعة، لا إعادة.
      await _markNeedsReview(request.opId, '${error.runtimeType}');
      return OperationOutcome(
        opId: request.opId,
        state: OperationState.needsReview,
        needsReviewReason: '${error.runtimeType}',
      );
    }

    try {
      late OperationOutcome outcome;
      await UnitOfWork(db).run((txn) async {
        final result = await commit(FinancialWriteSession(txn));
        await txn.completeOperation(request.opId,
            resultJson: jsonEncode({...result, 'external': external}));
        await txn.appendOperationEvent(request.opId, 'committed');
        outcome = OperationOutcome(
          opId: request.opId,
          state: OperationState.committed,
          result: {...result, 'external': external},
        );
      });
      return outcome;
    } catch (error) {
      // الخارجي نُفّذ لكن التثبيت فشل: مراجعة يدوية، لا إعادة تلقائية.
      await _markNeedsReview(request.opId, 'commit_failed:${error.runtimeType}');
      rethrow;
    }
  }

  Future<void> _markNeedsReview(String opId, String reason) async {
    try {
      await UnitOfWork(db).run((txn) async {
        await txn.markOperationNeedsReview(opId, reason);
        await txn.appendOperationEvent(opId, 'needs_review',
            detailJson: jsonEncode({'reason': reason}));
      });
    } catch (error) {
      _degraded = true;
      _degradedReason = '${error.runtimeType}';
      throw DegradedStorageException(
          'تعذّر تسجيل حالة «تحتاج مراجعة» بشكل دائم', cause: error);
    }
  }

  Future<void> _fail(String opId, String reason) async {
    try {
      await UnitOfWork(db).run((txn) async {
        await txn.failOperation(opId, reason);
        await txn.appendOperationEvent(opId, 'failed',
            detailJson: jsonEncode({'reason': reason}));
      });
    } catch (error) {
      _degraded = true;
      _degradedReason = '${error.runtimeType}';
      throw DegradedStorageException(
          'تعذّر تسجيل فشل العملية بشكل دائم', cause: error);
    }
  }

  /// النوايا المعلّقة بعد إعادة تشغيل: تُعرض فقط، ولا تُرسل تلقائياً.
  Future<List<PendingOperation>> pendingOperations() async {
    final rows = await ReadSession.run(
      db,
      (session) => session.query('operations',
          where: "status = 'pending'", orderBy: 'created_at ASC, op_id ASC'),
    );
    return [
      for (final row in rows)
        PendingOperation(
          opId: '${row['op_id']}',
          kind: '${row['kind']}',
          intentJson: row['intent_json']?.toString(),
          createdAt: '${row['created_at']}',
        )
    ];
  }

  /// قرار يدوي على نية معلّقة: لا إرسال، فقط للمراجعة أو الإفشال.
  Future<void> abandonPending(String opId, {required String reason}) async {
    await UnitOfWork(db).run((txn) async {
      await txn.markOperationNeedsReview(opId, reason);
      await txn.appendOperationEvent(opId, 'manual_resolution',
          detailJson: jsonEncode({'executed': false, 'reason': reason}));
    });
  }

  /// حل مراجعة يدوي بعد التحقق الخارجي:
  /// - executed=true: يُطبَّق أثر مالي عبر [commit] ثم committed.
  /// - executed=false: failed.
  Future<OperationOutcome> resolveReview(
    String opId, {
    required bool executed,
    Future<Map<String, dynamic>> Function(FinancialWriteSession session)?
        commit,
    String? note,
  }) async {
    late OperationOutcome outcome;
    await UnitOfWork(db).run((txn) async {
      final rows = await txn.query('operations',
          where: 'op_id = ? AND status = ?',
          whereArgs: [opId, 'needs_review'],
          limit: 1);
      if (rows.isEmpty) {
        throw StateError('العملية $opId ليست بانتظار مراجعة');
      }
      if (executed) {
        if (commit == null) {
          throw ArgumentError('commit مطلوب عند تأكيد التنفيذ');
        }
        final result = await commit(FinancialWriteSession(txn));
        final changed = await txn.update(
          'operations',
          {
            'status': 'committed',
            'result_json': jsonEncode(result),
            'committed_at': _stamp,
            'updated_at': _stamp,
          },
          where: "op_id = ? AND status = 'needs_review'",
          whereArgs: [opId],
        );
        if (changed != 1) throw StateError('تعذّر تثبيت قرار المراجعة');
        outcome = OperationOutcome(
            opId: opId, state: OperationState.committed, result: result);
      } else {
        await txn.failOperation(opId, note ?? 'أُغلقت يدوياً بعد المراجعة');
        outcome = OperationOutcome(opId: opId, state: OperationState.failed);
      }
      await txn.appendOperationEvent(opId, 'manual_resolution',
          detailJson: jsonEncode({'executed': executed, if (note != null) 'note': note}));
    });
    return outcome;
  }
}


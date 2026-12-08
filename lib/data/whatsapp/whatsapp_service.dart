import 'dart:convert';

import 'package:sqflite/sqflite.dart';

import '../../services/finance/finance_time.dart';
import '../access/read_session.dart';
import '../db/unit_of_work.dart';
import '../import/secret_scrubber.dart';
import '../models/whatsapp_rows.dart';

enum WaMessageKind { operation, reminder }

enum WaConsent { unknown, optedIn, optedOut, stopped }

enum WaDeliveryResult { sent, failed, unknown }

class WaEnqueueRequest {
  const WaEnqueueRequest({
    required this.opId,
    required this.subscriberId,
    required this.kind,
    required this.eventType,
    this.templateData = const {},
    this.scheduledAt,
    this.expiresAt,
    this.businessKey,
  });

  final String opId;
  final String subscriberId;
  final WaMessageKind kind;
  final String eventType;
  final Map<String, dynamic> templateData;
  final DateTime? scheduledAt;
  final DateTime? expiresAt;

  /// مرجع العملية التجارية: يمنع نفس الرسالة بمعرّفين مختلفين.
  final String? businessKey;
}

class WaEnqueueOutcome {
  const WaEnqueueOutcome({required this.row, required this.created});
  final WaOutboxRow row;
  final bool created;
}

/// طابور الواتساب الدائم: لا يرسل شيئاً بنفسه، ولا يتصل بأي خدمة.
///
/// - الموافقة الصريحة شرط لتذكيرات الواتساب؛ لا opt-in تلقائي أبداً.
/// - كل كتابة داخل `UnitOfWork` (ذرّية)، والمعرّف/idempotency يمنع التكرار.
/// - الإيقاف الطارئ وساعات الهدوء وحالة الطابور تبقى بعد إعادة التشغيل.
/// - نتيجة تسليم غامضة → `needs_review` بلا إعادة محاولة.
class WhatsappService {
  WhatsappService({required this.db, DateTime Function()? now})
      : _now = now ?? DateTime.now;

  final Database db;
  final DateTime Function() _now;

  static const String emergencyStopKey = 'emergency_stop';
  static const String quietHoursKey = 'quiet_hours';
  static const String sendModeKey = 'send_mode';

  String get _stamp => _now().toUtc().toIso8601String();

  // ───────── الموافقة ─────────

  Future<WaConsentRow?> consentOf(String subscriberId) =>
      ReadSession.run(db, (session) async {
        final row = await session.first('wa_consents',
            where: 'subscriber_id = ?', whereArgs: [subscriberId]);
        return row == null ? null : WaConsentRow(row);
      });

  /// تسجيل موافقة/رفض صريح مع سجل تاريخي. لا تُستدعى تلقائياً.
  Future<void> setConsent(String subscriberId, WaConsent consent,
          {String source = 'manual'}) =>
      UnitOfWork(db).run((txn) async {
        await txn.insert(
          'wa_consents',
          {
            'subscriber_id': subscriberId,
            'status': consent.name,
            'at': _stamp,
            'source': source,
          },
          conflictAlgorithm: ConflictAlgorithm.replace,
        );
        await txn.insert('wa_consent_history', {
          'subscriber_id': subscriberId,
          'status': consent.name,
          'at': _stamp,
          'raw_json': jsonEncode({'source': source}),
        });
      });

  // ───────── الحالة الدائمة ─────────

  Future<Object?> stateValue(String key) =>
      ReadSession.run(db, (session) async {
        final row =
            await session.first('wa_state', where: 'key = ?', whereArgs: [key]);
        if (row == null) return null;
        return jsonDecode('${row['value_json']}');
      });

  Future<void> _putState(UnitOfWorkTxn txn, String key, Object? value) =>
      txn.insert(
        'wa_state',
        {
          'key': key,
          'value_json': jsonEncode(value),
          'updated_at': _stamp,
        },
        conflictAlgorithm: ConflictAlgorithm.replace,
      );

  Future<void> activateEmergencyStop(String reason) =>
      UnitOfWork(db).run((txn) => _putState(txn, emergencyStopKey, {
            'active': true,
            'reason': reason,
            'at': _stamp,
          }));

  Future<void> clearEmergencyStop() =>
      UnitOfWork(db).run((txn) => _putState(txn, emergencyStopKey, {
            'active': false,
            'at': _stamp,
          }));

  Future<bool> emergencyStopActive() async {
    final value = await stateValue(emergencyStopKey);
    return value is Map && value['active'] == true;
  }

  Future<void> setQuietHours(
          {required bool enabled,
          required int startMinute,
          required int endMinute}) =>
      UnitOfWork(db).run((txn) => _putState(txn, quietHoursKey, {
            'enabled': enabled,
            'start': startMinute.clamp(0, 1439),
            'end': endMinute.clamp(0, 1439),
          }));

  static ({bool enabled, int start, int end}) _quietOf(Object? value) {
    if (value is Map) {
      return (
        enabled: value['enabled'] != false,
        start: ((value['start'] as num?) ?? 1320).toInt(),
        end: ((value['end'] as num?) ?? 540).toInt(),
      );
    }
    return (enabled: true, start: 22 * 60, end: 9 * 60);
  }

  Future<({bool enabled, int start, int end})> quietHours() async =>
      _quietOf(await stateValue(quietHoursKey));

  /// أول وقت مسموح لإرسال تذكير. رسائل العمليات لا تتأثر.
  Future<DateTime> nextReminderSlot(DateTime at) async =>
      _nextSlot(at, await quietHours());

  static DateTime _nextSlot(
      DateTime at, ({bool enabled, int start, int end}) quiet) {
    if (!quiet.enabled) return at;
    final wall = BaghdadTime.nowWall(at);
    final minute = wall.hour * 60 + wall.minute;
    final inQuiet = quiet.start <= quiet.end
        ? (minute >= quiet.start && minute < quiet.end)
        : (minute >= quiet.start || minute < quiet.end);
    if (!inQuiet) return at;
    var endWall = DateTime.utc(
        wall.year, wall.month, wall.day, quiet.end ~/ 60, quiet.end % 60);
    if (!endWall.isAfter(wall)) endWall = endWall.add(const Duration(days: 1));
    // نهاية الهدوء ساعة جدارية بغدادية → نحوّلها للحظة مطلقة.
    return endWall.subtract(BaghdadTime.offset);
  }

  // ───────── الطابور ─────────

  Future<WaEnqueueOutcome> enqueue(WaEnqueueRequest request) async {
    late WaEnqueueOutcome outcome;
    await UnitOfWork(db).run((txn) async {
      final existing = await txn.query('wa_outbox',
          where: 'op_id = ?', whereArgs: [request.opId], limit: 1);
      if (existing.isNotEmpty) {
        outcome =
            WaEnqueueOutcome(row: WaOutboxRow(existing.first), created: false);
        return;
      }
      final consent = await txn.query('wa_consents',
          where: 'subscriber_id = ?',
          whereArgs: [request.subscriberId],
          limit: 1);
      final status = consent.isEmpty ? 'unknown' : '${consent.first['status']}';
      if (request.kind == WaMessageKind.reminder && status != 'optedIn') {
        throw StateError('لا موافقة صريحة على رسائل الواتساب لهذا المشترك');
      }
      if (status == 'stopped' || status == 'optedOut') {
        throw StateError('المشترك رافض/موقوف لرسائل الواتساب');
      }
      final payload = jsonEncode(SecretScrubber.scrub(request.templateData));
      try {
        await txn.insert('wa_outbox', {
          'op_id': request.opId,
          'kind': request.kind == WaMessageKind.operation
              ? 'operation'
              : 'reminder',
          'payload_json': payload,
          'status': 'queued',
          'rejected': 0,
          'attempts': 0,
          'subscriber_id': request.subscriberId,
          'event_type': request.eventType,
          'scheduled_at': request.scheduledAt?.toUtc().toIso8601String(),
          'expires_at': request.expiresAt?.toUtc().toIso8601String(),
          'business_key': request.businessKey,
          'created_at': _stamp,
          'updated_at': _stamp,
        });
      } on DatabaseException catch (error) {
        if (error.isUniqueConstraintError()) {
          final row = await txn.query('wa_outbox',
              where: 'business_key = ?',
              whereArgs: [request.businessKey],
              limit: 1);
          outcome =
              WaEnqueueOutcome(row: WaOutboxRow(row.first), created: false);
          return;
        }
        rethrow;
      }
      final row = await txn.query('wa_outbox',
          where: 'op_id = ?', whereArgs: [request.opId], limit: 1);
      outcome = WaEnqueueOutcome(row: WaOutboxRow(row.first), created: true);
    });
    return outcome;
  }

  /// الطابور كما يراه المرسل: غير مرفوض وبحالة قابلة للإرسال.
  static const String pendingOutboxWhere =
      "rejected = 0 AND status IN ('queued','held','sending')";

  Future<List<WaOutboxRow>> outbox({bool onlyPending = true}) =>
      ReadSession.run(db, (session) async {
        final rows = await session.query(
          'wa_outbox',
          where: onlyPending ? pendingOutboxWhere : null,
          orderBy: 'created_at ASC, op_id ASC',
        );
        return [for (final row in rows) WaOutboxRow(row)];
      });

  /// صفحة من الطابور بترقيم حتمي (نفس ترتيب [outbox]).
  Future<({int total, List<WaOutboxRow> items})> outboxPage({
    bool onlyPending = true,
    int limit = 50,
    int offset = 0,
  }) =>
      ReadSession.run(db, (session) async {
        final where = onlyPending ? pendingOutboxWhere : null;
        final total = await session.count('wa_outbox', where: where);
        final rows = await session.query(
          'wa_outbox',
          where: where,
          orderBy: 'created_at ASC, op_id ASC',
          limit: limit,
          offset: offset,
        );
        return (
          total: total,
          items: [for (final row in rows) WaOutboxRow(row)],
        );
      });

  Future<WaOutboxRow?> outboxItem(String opId) =>
      ReadSession.run(db, (session) async {
        final row = await session
            .first('wa_outbox', where: 'op_id = ?', whereArgs: [opId]);
        return row == null ? null : WaOutboxRow(row);
      });

  /// إلغاء تذكيرات قديمة لمشترك: لا يمس رسائل العمليات ولا الرسائل المرسلة.
  Future<int> cancelStaleReminders({
    required String subscriberId,
    required Set<String> eventTypes,
    required String reason,
  }) =>
      UnitOfWork(db).run((txn) async {
        if (eventTypes.isEmpty) return 0;
        final marks = List.filled(eventTypes.length, '?').join(',');
        return txn.update(
          'wa_outbox',
          {'status': 'cancelled', 'error': reason, 'updated_at': _stamp},
          where:
              "subscriber_id = ? AND kind = 'reminder' AND status IN ('queued','held') AND event_type IN ($marks)",
          whereArgs: [subscriberId, ...eventTypes],
        );
      });

  /// يحجز رسالة للإرسال. يرجع null إذا كان الإيقاف الطارئ فعالاً، أو التذكير
  /// داخل ساعات الهدوء/لم يحن وقته. رسائل العمليات تتجاوز ساعات الهدوء.
  Future<WaOutboxRow?> claimForSend(String opId) =>
      UnitOfWork(db).run((txn) async {
        final stop = await txn.query('wa_state',
            where: 'key = ?', whereArgs: [emergencyStopKey], limit: 1);
        if (stop.isNotEmpty) {
          final value = jsonDecode('${stop.first['value_json']}');
          if (value is Map && value['active'] == true) return null;
        }
        final rows = await txn.query('wa_outbox',
            where: 'op_id = ? AND status = ?',
            whereArgs: [opId, 'queued'],
            limit: 1);
        if (rows.isEmpty) return null;
        final row = rows.first;
        final scheduled = DateTime.tryParse('${row['scheduled_at'] ?? ''}');
        if (scheduled != null && scheduled.isAfter(_now())) return null;
        if ('${row['kind']}' == 'reminder') {
          final quietRow = await txn.query('wa_state',
              where: 'key = ?', whereArgs: [quietHoursKey], limit: 1);
          final quiet = _quietOf(quietRow.isEmpty
              ? null
              : jsonDecode('${quietRow.first['value_json']}'));
          if (_nextSlot(_now(), quiet).isAfter(_now())) return null;
        }
        final attempts = ((row['attempts'] as num?) ?? 0).toInt() + 1;
        final changed = await txn.update(
          'wa_outbox',
          {'status': 'sending', 'attempts': attempts, 'updated_at': _stamp},
          where: 'op_id = ? AND status = ?',
          whereArgs: [opId, 'queued'],
        );
        if (changed != 1) return null;
        final updated = await txn.query('wa_outbox',
            where: 'op_id = ?', whereArgs: [opId], limit: 1);
        return WaOutboxRow(updated.first);
      });

  /// نتيجة التسليم. `unknown` = غامضة → needs_review ولا تُعاد تلقائياً.
  Future<void> markDelivery(String opId, WaDeliveryResult result,
          {String? detail}) =>
      UnitOfWork(db).run((txn) async {
        final rows = await txn.query('wa_outbox',
            where: 'op_id = ?', whereArgs: [opId], limit: 1);
        if (rows.isEmpty) throw StateError('رسالة غير موجودة: $opId');
        final row = rows.first;
        final status = '${row['status']}';
        if (status == 'needs_review' && result == WaDeliveryResult.unknown) {
          return; // تكرار نفس النتيجة الغامضة: لا شيء جديد
        }
        if (status == 'sent' ||
            status == 'cancelled' ||
            status == 'needs_review') {
          throw StateError('لا يمكن تغيير نتيجة نهائية ($status)');
        }
        final next = switch (result) {
          WaDeliveryResult.sent => 'sent',
          WaDeliveryResult.failed => 'failed',
          WaDeliveryResult.unknown => 'needs_review',
        };
        await txn.update(
          'wa_outbox',
          {'status': next, 'error': detail, 'updated_at': _stamp},
          where: 'op_id = ?',
          whereArgs: [opId],
        );
        await txn.insert('wa_comm_log', {
          'subscriber_id': row['subscriber_id'],
          'event_type': row['event_type'],
          'status': next,
          'at': _stamp,
          'raw_json': jsonEncode({'opId': opId, 'detail': detail}),
        });
      });

  /// إعادة إرسال يدوية لفشل مؤكد فقط. `needs_review` لا تُعاد أبداً.
  Future<void> retryFailedManually(String opId) =>
      UnitOfWork(db).run((txn) async {
        final changed = await txn.update(
          'wa_outbox',
          {'status': 'queued', 'updated_at': _stamp},
          where: "op_id = ? AND status = 'failed'",
          whereArgs: [opId],
        );
        if (changed != 1) {
          throw StateError('لا يمكن إعادة المحاولة إلا لفشل مؤكد (failed)');
        }
      });

  /// بعد تسجيل موافقة صريحة: الرسائل المحجوزة بسبب الموافقة فقط تعود للطابور.
  /// لا يمس المحجوز لأسباب أخرى (هاتف/بيانات) ولا المرسل ولا النهائي.
  Future<int> requeueHeldForConsent(String subscriberId) =>
      UnitOfWork(db).run((txn) => txn.update(
            'wa_outbox',
            {'status': 'queued', 'error': null, 'updated_at': _stamp},
            where:
                "subscriber_id = ? AND status = 'held' AND error = 'consent_required'",
            whereArgs: [subscriberId],
          ));

  /// إدراج رسالة مجهزة للإرسال عبر البوابة (الحمولة عقد `OutgoingMessage`).
  /// الموافقة الصريحة شرط دائماً: لا إرسال عبر البوابة بموافقة مجهولة أو مرفوضة.
  Future<WaEnqueueOutcome> enqueuePrepared({
    required String opId,
    required String subscriberId,
    required String kind,
    required String eventType,
    required Map<String, dynamic> payload,
    DateTime? scheduledAt,
    DateTime? expiresAt,
    String? businessKey,
  }) async {
    late WaEnqueueOutcome outcome;
    await UnitOfWork(db).run((txn) async {
      final existing = await txn.query('wa_outbox',
          where: 'op_id = ?', whereArgs: [opId], limit: 1);
      if (existing.isNotEmpty) {
        outcome =
            WaEnqueueOutcome(row: WaOutboxRow(existing.first), created: false);
        return;
      }
      final consent = await txn.query('wa_consents',
          where: 'subscriber_id = ?', whereArgs: [subscriberId], limit: 1);
      final status = consent.isEmpty ? 'unknown' : '${consent.first['status']}';
      if (status != 'optedIn') {
        throw StateError(
            'لا موافقة صريحة على رسائل الواتساب لهذا المشترك ($status)');
      }
      try {
        await txn.insert('wa_outbox', {
          'op_id': opId,
          'kind': kind,
          'payload_json': jsonEncode(SecretScrubber.scrub(payload)),
          'status': 'queued',
          'rejected': 0,
          'attempts': 0,
          'subscriber_id': subscriberId,
          'event_type': eventType,
          'scheduled_at': scheduledAt?.toUtc().toIso8601String(),
          'expires_at': expiresAt?.toUtc().toIso8601String(),
          'business_key': businessKey,
          'created_at': _stamp,
          'updated_at': _stamp,
        });
      } on DatabaseException catch (error) {
        if (error.isUniqueConstraintError()) {
          final row = await txn.query('wa_outbox',
              where: 'business_key = ?', whereArgs: [businessKey], limit: 1);
          outcome =
              WaEnqueueOutcome(row: WaOutboxRow(row.first), created: false);
          return;
        }
        rethrow;
      }
      final row = await txn.query('wa_outbox',
          where: 'op_id = ?', whereArgs: [opId], limit: 1);
      outcome = WaEnqueueOutcome(row: WaOutboxRow(row.first), created: true);
    });
    return outcome;
  }

  /// البوابة استلمت الرسالة (ليس دليل تسليم). ينتقل sending → accepted.
  Future<void> markAccepted(String opId,
          {required String gatewayId, required String gatewayStatus}) =>
      UnitOfWork(db).run((txn) async {
        final rows = await txn.query('wa_outbox',
            where: 'op_id = ?', whereArgs: [opId], limit: 1);
        if (rows.isEmpty) throw StateError('رسالة غير موجودة: $opId');
        final current = '${rows.first['status']}';
        if (current == 'accepted') return;
        if (current != 'sending') {
          throw StateError('لا يمكن قبول رسالة بحالة $current');
        }
        final changed = await txn.update(
          'wa_outbox',
          {'status': 'accepted', 'error': null, 'updated_at': _stamp},
          where: "op_id = ? AND status = 'sending'",
          whereArgs: [opId],
        );
        if (changed != 1) throw StateError('تغيّرت حالة الرسالة أثناء القبول');
        await txn.insert('wa_comm_log', {
          'subscriber_id': rows.first['subscriber_id'],
          'event_type': rows.first['event_type'],
          'status': 'accepted',
          'at': _stamp,
          'raw_json': jsonEncode({
            'opId': opId,
            'gatewayId': gatewayId,
            'gatewayStatus': gatewayStatus,
          }),
        });
      });

  /// إعادة الرسالة المحجوزة إلى الطابور بعد فشل نقل مؤكد أو غامض.
  /// مفتاح منع التكرار نفسه يجعل إعادة المحاولة آمنة بلا إرسال مزدوج.
  Future<void> requeueForRetry(String opId, {required String reason}) =>
      UnitOfWork(db).run((txn) async {
        final changed = await txn.update(
          'wa_outbox',
          {'status': 'queued', 'error': reason, 'updated_at': _stamp},
          where: "op_id = ? AND status = 'sending'",
          whereArgs: [opId],
        );
        if (changed != 1) {
          final rows = await txn.query('wa_outbox',
              where: 'op_id = ?', whereArgs: [opId], limit: 1);
          if (rows.isNotEmpty && '${rows.first['status']}' == 'queued') return;
          throw StateError('لا يمكن إعادة رسالة بهذه الحالة إلى الطابور');
        }
      });

  /// إلغاء رسالة لم تُرسل بعد (queued/held). لا يمس المرسل ولا النهائي.
  Future<void> cancelOutbox(String opId, {required String reason}) =>
      UnitOfWork(db).run((txn) async {
        final changed = await txn.update(
          'wa_outbox',
          {'status': 'cancelled', 'error': reason, 'updated_at': _stamp},
          where: "op_id = ? AND status IN ('queued','held')",
          whereArgs: [opId],
        );
        if (changed == 1) return;
        final rows = await txn.query('wa_outbox',
            where: 'op_id = ?', whereArgs: [opId], limit: 1);
        if (rows.isNotEmpty && '${rows.first['status']}' == 'cancelled') return;
        throw StateError('لا يمكن إلغاء رسالة بهذه الحالة');
      });

  // ───────── القوالب ─────────

  Future<List<WaTemplateRow>> templates() =>
      ReadSession.run(db, (session) async {
        final rows = await session.query('wa_templates',
            orderBy: 'event_type ASC, variant_id ASC');
        return [for (final row in rows) WaTemplateRow(row)];
      });

  Future<List<WaActiveTemplateRow>> activeTemplates() =>
      ReadSession.run(db, (session) async {
        final rows = await session.query('wa_active_templates',
            orderBy: 'event_type ASC');
        return [for (final row in rows) WaActiveTemplateRow(row)];
      });

  Future<bool> hasTemplate(String eventType, String variantId) =>
      ReadSession.run(db, (session) async {
        final row = await session.first('wa_templates',
            where: 'event_type = ? AND variant_id = ?',
            whereArgs: [eventType, variantId]);
        return row != null;
      });

  Future<void> putTemplate(String eventType, String variantId, String text,
          {String? name}) =>
      UnitOfWork(db).run((txn) async {
        await txn.insert(
          'wa_templates',
          {
            'event_type': eventType,
            'variant_id': variantId,
            'name': name,
            'text': text,
          },
          conflictAlgorithm: ConflictAlgorithm.replace,
        );
      });

  Future<void> setActiveTemplate(String eventType, String variantId) =>
      UnitOfWork(db).run((txn) async {
        await txn.insert(
          'wa_active_templates',
          {'event_type': eventType, 'variant_id': variantId},
          conflictAlgorithm: ConflictAlgorithm.replace,
        );
      });

  Future<String?> activeTemplate(String eventType) =>
      ReadSession.run(db, (session) async {
        final row = await session.first('wa_active_templates',
            where: 'event_type = ?', whereArgs: [eventType]);
        return row?['variant_id']?.toString();
      });

  // ───────── إدارة المواعيد ─────────

  /// إعادة جدولة رسالة لم تُرسل بعد (queued/held) وتحديث الحمولة نفسها في
  /// نفس المعاملة حتى لا يُرسل العقد القديم بموعد مختلف عن الصف.
  Future<WaOutboxRow> rescheduleOutbox(
    String opId, {
    required DateTime scheduledAt,
    DateTime? expiresAt,
  }) =>
      UnitOfWork(db).run((txn) async {
        final rows = await txn.query('wa_outbox',
            where: "op_id = ? AND status IN ('queued','held')",
            whereArgs: [opId],
            limit: 1);
        if (rows.isEmpty) {
          throw StateError('لا يمكن إعادة جدولة رسالة بهذه الحالة');
        }
        final row = rows.first;
        final effectiveExpiry = expiresAt ??
            DateTime.tryParse('${row['expires_at'] ?? ''}');
        if (effectiveExpiry != null && !effectiveExpiry.isAfter(scheduledAt)) {
          throw ArgumentError.value(scheduledAt, 'scheduledAt',
              'موعد الإرسال يجب أن يسبق انتهاء الصلاحية');
        }
        final decoded = jsonDecode('${row['payload_json']}');
        if (decoded is! Map) {
          throw StateError('حمولة الرسالة غير قابلة لإعادة الجدولة');
        }
        final payload = Map<String, dynamic>.from(decoded)
          ..['scheduledAt'] = scheduledAt.toUtc().toIso8601String();
        if (effectiveExpiry != null) {
          payload['expiresAt'] = effectiveExpiry.toUtc().toIso8601String();
        }
        final changed = await txn.update(
          'wa_outbox',
          {
            'scheduled_at': scheduledAt.toUtc().toIso8601String(),
            'expires_at': effectiveExpiry?.toUtc().toIso8601String(),
            'payload_json': jsonEncode(payload),
            'error': null,
            'updated_at': _stamp,
          },
          where: 'op_id = ? AND status = ?',
          whereArgs: [opId, row['status']],
        );
        if (changed != 1) throw StateError('تغيّرت حالة الرسالة أثناء إعادة الجدولة');
        final updated =
            await txn.query('wa_outbox', where: 'op_id = ?', whereArgs: [opId], limit: 1);
        return WaOutboxRow(updated.first);
      });
}

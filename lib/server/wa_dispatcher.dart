import 'dart:async';
import 'dart:convert';

import 'package:sqflite/sqflite.dart';

import '../data/db/unit_of_work.dart';
import '../data/whatsapp/reminder_obsolescence.dart';
import '../data/whatsapp/whatsapp_service.dart';
import '../services/messaging/gateway_models.dart';
import '../services/reminder_flow.dart';
import 'clock.dart';
import 'wa_gateway.dart';

/// ملخص دورة جدولة واحدة: أعداد وحالة فقط، بلا نص رسالة أو هاتف أو أسرار.
class WaDispatchTick {
  const WaDispatchTick({
    this.skipped = false,
    this.skipReason,
    this.recovered = 0,
    this.expired = 0,
    this.attempted = 0,
    this.accepted = 0,
    this.requeued = 0,
    this.reconciled = 0,
    this.cursor,
    this.error,
  });

  const WaDispatchTick.skipped(String reason)
      : this(skipped: true, skipReason: reason);

  final bool skipped;
  final String? skipReason;
  final int recovered;
  final int expired;
  final int attempted;
  final int accepted;
  final int requeued;
  final int reconciled;
  final String? cursor;

  /// نوع الخطأ فقط (مثل GatewayOffline) — لا تفاصيل قد تحوي بيانات.
  final String? error;

  Map<String, Object?> toJson() => {
        'skipped': skipped,
        if (skipReason != null) 'skipReason': skipReason,
        'recovered': recovered,
        'expired': expired,
        'attempted': attempted,
        'accepted': accepted,
        'requeued': requeued,
        'reconciled': reconciled,
        'cursor': cursor,
        'error': error,
      };
}

/// خدمة الجدولة الخلفية للواتساب داخل السيرفر المركزي.
///
/// - **معطّلة افتراضياً**: لا ترسل شيئاً حتى تُفعَّل صراحةً
///   (`dispatch_enabled`) أو تُستدعى [tick] يدوياً بـ`force`.
/// - **احترام كامل** للموافقة والإيقاف الطارئ وساعات الهدوء ووضع الإرسال عبر
///   `WhatsappService.claimForSend` نفسه، فلا توجد قواعد إرسال موازية.
/// - **الاستلام ليس تسليماً**: الحالة المحلية `accepted` تعني أن البوابة
///   استلمت الرسالة فقط؛ `sent/delivered/read` تأتي من استعلام حالة البوابة.
/// - **الانهيار لا يعيد الإرسال**: أي صف بقي `sending` من عملية سابقة يتحول
///   عند البدء إلى `needs_review` (سبب `interrupted`) ولا يُعاد تلقائياً.
/// - **دور واحد كاتب**: في وضع الاحتياطي ([primary] = false) لا ترسل الخدمة
///   شيئاً؛ التحويل يدوي بعد إثبات عزل الرئيسي.
/// - لا تحفظ نص الرسالة ولا الهاتف في أي سجل؛ سجل التدقيق يحوي المعرّف والحالة
///   والسبب فقط.
class WaDispatcher {
  WaDispatcher({
    required this.db,
    required this.clock,
    this.gateway,
    this.interval = const Duration(seconds: 30),
    this.batchSize = 20,
    this.maxAttempts = 10,
    this.maxPagesPerTick = 10,
    this.primary = true,
    this.mayWrite,
  });

  final Database db;
  final Clock clock;
  final WaGateway? gateway;
  final Duration interval;
  final int batchSize;
  final int maxAttempts;
  final int maxPagesPerTick;

  /// هل هذه الحاسبة السيرفر الرئيسي؟ الاحتياطي لا يرسل.
  final bool primary;

  /// حالة الدور الحية (سياج/احتياطي) تُفحص قبل كل دورة، لا عند الإقلاع فقط.
  final Future<bool> Function()? mayWrite;

  static const String enabledKey = 'dispatch_enabled';
  static const String deliveryCursorKey = 'delivery_cursor';
  static const String lastTickKey = 'dispatch_last_tick';

  /// الحالات النهائية التي لا يُسمح بالرجوع منها إلى حالة أدنى.
  static const Map<String, int> _rank = {
    'queued': 0,
    'held': 2,
    'sending': 1,
    'accepted': 1,
    'failed': 2,
    'cancelled': 2,
    'simulated': 2,
    'needs_review': 2,
    'sent': 3,
    'delivered': 4,
    'read': 5,
  };

  Timer? _timer;
  bool _ticking = false;

  bool get isRunning => _timer != null;

  String get _stamp => clock().toUtc().toIso8601String();

  // ───────── التفعيل والدورة ─────────

  Future<bool> enabled() async => await stateValue(enabledKey) == true;

  Future<void> setEnabled(bool value) => _putState(enabledKey, value);

  Future<Object?> stateValue(String key) async {
    final rows = await db
        .query('wa_state', where: 'key = ?', whereArgs: [key], limit: 1);
    if (rows.isEmpty) return null;
    try {
      return jsonDecode('${rows.first['value_json']}');
    } catch (_) {
      return null;
    }
  }

  Future<void> _putState(String key, Object? value) =>
      UnitOfWork(db).run((txn) => txn.insert(
            'wa_state',
            {
              'key': key,
              'value_json': jsonEncode(value),
              'updated_at': _stamp,
            },
            conflictAlgorithm: ConflictAlgorithm.replace,
          ));

  /// يشغّل المؤقّت الدوري؛ [recover] يستصلح `sending` العالقة من عملية سابقة
  /// مرة واحدة قبل أول دورة (يجب أن تُستدعى قبل وجود أي إرسال جارٍ).
  Future<void> start({bool recover = true}) async {
    if (_timer != null) return;
    if (recover) await _recoverInterrupted();
    _timer = Timer.periodic(interval, (_) => unawaited(tick()));
  }

  /// يوقف المؤقّت وينتظر انتهاء دورة جارية (بحد أقصى ~5 ثوان).
  Future<void> stop() async {
    _timer?.cancel();
    _timer = null;
    for (var i = 0; i < 500 && _ticking; i++) {
      await Future<void>.delayed(const Duration(milliseconds: 10));
    }
  }

  /// دورة واحدة: انتهاء الصلاحية ثم الإرسال المستحق ثم تسوية حالة البوابة.
  ///
  /// [force] يتجاوز مفتاح التفعيل (أمر صريح من المشغّل)، لكنه لا يتجاوز دور
  /// الاحتياطي ولا الإيقاف الطارئ ولا ساعات الهدوء ولا وضع الإرسال.
  Future<WaDispatchTick> tick({bool force = false}) async {
    if (_ticking) return const WaDispatchTick.skipped('busy');
    _ticking = true;
    try {
      if (!primary) return const WaDispatchTick.skipped('backup_role');
      final gate = mayWrite;
      if (gate != null && !await gate()) {
        return const WaDispatchTick.skipped('write_fenced');
      }
      if (!force && !await enabled()) {
        return const WaDispatchTick.skipped('disabled');
      }
      var expired = 0;
      var attempted = 0;
      var accepted = 0;
      var requeued = 0;
      var reconciled = 0;
      String? cursor;
      String? error;

      try {
        expired = await _expireOverdue();
      } catch (e) {
        error = _errorName(e);
      }
      try {
        final outcome = await _dispatchDue();
        attempted = outcome.attempted;
        accepted = outcome.accepted;
        requeued = outcome.requeued;
        error = outcome.error ?? error;
      } catch (e) {
        error = _errorName(e);
      }
      try {
        final outcome = await _reconcile();
        reconciled = outcome.reconciled;
        cursor = outcome.cursor;
        error = outcome.error ?? error;
      } catch (e) {
        error = _errorName(e);
      }

      final report = WaDispatchTick(
        expired: expired,
        attempted: attempted,
        accepted: accepted,
        requeued: requeued,
        reconciled: reconciled,
        cursor: cursor,
        error: error,
      );
      await _putState(lastTickKey, {'at': _stamp, ...report.toJson()});
      return report;
    } finally {
      _ticking = false;
    }
  }

  static String _errorName(Object error) => error.runtimeType.toString();

  // ───────── الاستصلاح بعد الانهيار ─────────

  /// أي `sending` متبقٍ من عملية سابقة: مصيره غامض، فلا يُعاد أبداً.
  /// يُحوَّل إلى `needs_review` بسبب `interrupted` (نفس سياسة عقد البوابة).
  Future<int> _recoverInterrupted() async {
    if (_ticking) return 0;
    _ticking = true;
    try {
      return await UnitOfWork(db).run((txn) async {
        final rows =
            await txn.query('wa_outbox', where: "status = 'sending'");
        final now = _stamp;
        var recovered = 0;
        for (final row in rows) {
          final changed = await txn.update(
            'wa_outbox',
            {'status': 'needs_review', 'error': 'interrupted', 'updated_at': now},
            where: "op_id = ? AND status = 'sending'",
            whereArgs: [row['op_id']],
          );
          if (changed == 1) {
            recovered++;
            await _log(txn, row, 'needs_review', {'reason': 'interrupted'});
          }
        }
        return recovered;
      });
    } finally {
      _ticking = false;
    }
  }

  // ───────── انتهاء الصلاحية ─────────

  Future<int> _expireOverdue() async {
    final now = _stamp;
    return UnitOfWork(db).run((txn) async {
      final rows = await txn.query(
        'wa_outbox',
        where:
            "status IN ('queued','held') AND expires_at IS NOT NULL AND expires_at <> '' AND expires_at <= ?",
        whereArgs: [now],
      );
      for (final row in rows) {
        final changed = await txn.update(
          'wa_outbox',
          {'status': 'cancelled', 'error': 'expired', 'updated_at': now},
          where: "op_id = ? AND status IN ('queued','held')",
          whereArgs: [row['op_id']],
        );
        if (changed == 1) {
          await _log(txn, row, 'cancelled', {'reason': 'expired'});
        }
      }
      return rows.length;
    });
  }

  // ───────── الإرسال المستحق ─────────

  Future<({int attempted, int accepted, int requeued, String? error})>
      _dispatchDue() async {
    final gateway = this.gateway;
    if (gateway == null) {
      return (attempted: 0, accepted: 0, requeued: 0, error: null);
    }
    final wa = WhatsappService(db: db, now: clock);
    if (await wa.emergencyStopActive()) {
      return (attempted: 0, accepted: 0, requeued: 0, error: null);
    }
    final rawMode = await wa.stateValue(WhatsappService.sendModeKey);
    final mode = rawMode is String ? rawMode : 'manual';
    // الإرسال التلقائي فقط في الوضع التلقائي؛ المحاكاة ترسل رسائل المحاكاة فقط.
    if (mode != 'auto' && mode != 'dryRun') {
      return (attempted: 0, accepted: 0, requeued: 0, error: null);
    }

    final now = _stamp;
    final due = await db.query(
      'wa_outbox',
      columns: ['op_id'],
      where:
          "status = 'queued' AND rejected = 0 AND (scheduled_at IS NULL OR scheduled_at = '' OR scheduled_at <= ?) AND (expires_at IS NULL OR expires_at = '' OR expires_at > ?)",
      whereArgs: [now, now],
      orderBy: 'scheduled_at ASC, created_at ASC, op_id ASC',
      limit: batchSize,
    );

    var attempted = 0;
    var accepted = 0;
    var requeued = 0;
    String? error;
    for (final row in due) {
      final opId = '${row['op_id']}';
      final item = await wa.outboxItem(opId);
      if (item == null || item.status != 'queued') continue;

      if (item.attempts >= maxAttempts) {
        await _setState(opId, 'needs_review', 'retry_limit',
            allowed: const {'queued'});
        continue;
      }

      OutgoingMessage message;
      try {
        final decoded = jsonDecode(item.payloadJson);
        if (decoded is! Map) throw const FormatException('payload');
        message = OutgoingMessage.fromJson(Map<String, dynamic>.from(decoded));
      } catch (_) {
        await _setState(opId, 'needs_review', 'invalid_payload',
            allowed: const {'queued'});
        continue;
      }

      if (mode == 'dryRun' && !message.dryRun) continue;
      if (!await _subscriberPhoneMatches(message)) {
        await _setState(opId, 'held', 'phone_mismatch',
            allowed: const {'queued'});
        continue;
      }
      final blocked =
          await wa.sendBlockReason(message.subscriberId, message.eventType);
      if (blocked != null) {
        await _setState(opId, 'held', blocked, allowed: const {'queued'});
        continue;
      }

      // تسديد أو تجديد بعد تجهيز التذكير: يُلغى ولا يُرسل.
      final obsolete = await ReminderObsolescence.reasonFor(db, opId);
      if (obsolete != null) {
        await _setState(
            opId,
            obsolete == ReminderObsolescence.unverifiable ? 'held' : 'cancelled',
            obsolete,
            allowed: const {'queued'});
        continue;
      }

      final claimed = await wa.claimForSend(opId);
      if (claimed == null) continue; // الإيقاف الطارئ أو ساعات الهدوء أو الموعد
      attempted++;
      try {
        final ack = await gateway.enqueue(message);
        await wa.markAccepted(opId,
            gatewayId: ack.gatewayId ?? '', gatewayStatus: ack.status);
        accepted++;
      } catch (caught) {
        await wa.requeueForRetry(opId, reason: _errorName(caught));
        requeued++;
        error = _errorName(caught);
        // فشل النقل يعني على الأرجح انقطاع البوابة؛ نوقف بقية الدفعة.
        break;
      }
    }
    return (
      attempted: attempted,
      accepted: accepted,
      requeued: requeued,
      error: error,
    );
  }

  /// نفس الرقم بصيغتين (07.. و9647..) ليس تغيّر هاتف.
  static bool samePhone(String stored, String sent) =>
      stored.trim() == sent ||
      (ReminderFlow.normalizePhone(stored) != null &&
          ReminderFlow.normalizePhone(stored) ==
              ReminderFlow.normalizePhone(sent));

  Future<bool> _subscriberPhoneMatches(OutgoingMessage message) async {
    final rows = await db.query('subscribers',
        where: 'id = ? OR portal_subscription_id = ?',
        whereArgs: [message.subscriberId, message.subscriberId],
        limit: 1);
    if (rows.isEmpty) return false;
    return samePhone('${rows.first['phone'] ?? ''}', message.phone);
  }

  // ───────── تسوية حالة التسليم مع البوابة ─────────

  Future<({int reconciled, String? cursor, String? error})>
      _reconcile() async {
    final gateway = this.gateway;
    if (gateway == null) {
      return (reconciled: 0, cursor: null, error: null);
    }
    var cursor = await _cursor();
    var reconciled = 0;
    String? error;
    for (var page = 0; page < maxPagesPerTick; page++) {
      WaGatewayPage result;
      try {
        result = await gateway.queryMessages(since: cursor, limit: 200);
      } catch (e) {
        error = _errorName(e);
        break;
      }
      for (final message in result.items) {
        if (await _applyGatewayMessage(message)) reconciled++;
      }
      final next = result.nextCursor;
      if (next == null || next.isEmpty || next == cursor) break;
      cursor = next;
      // يُحفظ بعد كل صفحة: الانهيار لا يفقد التقدم المطبَّق.
      await _putState(deliveryCursorKey, cursor);
    }
    return (reconciled: reconciled, cursor: cursor, error: error);
  }

  Future<String?> _cursor() async {
    final value = await stateValue(deliveryCursorKey);
    return value is String && value.isNotEmpty ? value : null;
  }

  /// يطابق رسالة البوابة برسالة الطابور عبر مفتاح منع التكرار (business key)
  /// ولا يغيّر صفاً إرساله جارٍ في هذه العملية. الحالات لا ترجع للخلف:
  /// sent ← delivered ← read ترقية فقط، والنهائية لا تُستبدل بحالة أدنى.
  Future<bool> _applyGatewayMessage(WaGatewayMessage message) async {
    final mapped = _mapGatewayStatus(message);
    if (mapped == null) return false;
    final (next, reason) = mapped;
    return UnitOfWork(db).run((txn) async {
      final rows = await txn.query(
        'wa_outbox',
        where: 'business_key = ? OR op_id = ?',
        whereArgs: [message.idempotencyKey, message.idempotencyKey],
        limit: 1,
      );
      if (rows.isEmpty) return false;
      final row = rows.first;
      final current = '${row['status'] ?? ''}';
      if (current == 'sending') return false;
      if (current == next) return false;
      final currentRank = _rank[current] ?? 0;
      final nextRank = _rank[next] ?? 0;
      if (nextRank < currentRank) return false;
      final changed = await txn.update(
        'wa_outbox',
        {'status': next, 'error': reason, 'updated_at': _stamp},
        where: 'op_id = ? AND status = ?',
        whereArgs: [row['op_id'], current],
      );
      if (changed == 1) {
        await _log(txn, row, next, {'reason': reason, 'source': 'gateway'});
      }
      return changed == 1;
    });
  }

  static (String, String?)? _mapGatewayStatus(WaGatewayMessage message) =>
      switch (message.status) {
        'scheduled' || 'queued' || 'sending' => ('accepted', null),
        'held' => ('held', message.holdReason ?? 'gateway_held'),
        'sent' => ('sent', null),
        'delivered' => ('delivered', null),
        'read' => ('read', null),
        'failed' => ('failed', message.errorCode ?? 'gateway_failed'),
        'cancelled' => ('cancelled', 'gateway_cancelled'),
        'simulated' => ('simulated', null),
        'unknown' => ('needs_review', 'gateway_unknown'),
        _ => null,
      };

  // ───────── كتابات مساعدة ─────────

  Future<bool> _setState(String opId, String status, String? reason,
          {required Set<String> allowed}) =>
      UnitOfWork(db).run((txn) async {
        final rows = await txn.query('wa_outbox',
            where: 'op_id = ?', whereArgs: [opId], limit: 1);
        if (rows.isEmpty) return false;
        final row = rows.first;
        final current = '${row['status'] ?? ''}';
        if (!allowed.contains(current)) return false;
        final changed = await txn.update(
          'wa_outbox',
          {'status': status, 'error': reason, 'updated_at': _stamp},
          where: 'op_id = ? AND status = ?',
          whereArgs: [opId, current],
        );
        if (changed == 1) await _log(txn, row, status, {'reason': reason});
        return changed == 1;
      });

  /// سجل تدقيق دائم: المعرّف والحالة والسبب فقط، بلا نص أو هاتف أو حمولة.
  Future<void> _log(UnitOfWorkTxn txn, Map<String, Object?> row, String status,
          Map<String, Object?> detail) =>
      txn.insert('wa_comm_log', {
        'subscriber_id': row['subscriber_id'],
        'event_type': row['event_type'],
        'status': status,
        'at': _stamp,
        'raw_json': jsonEncode({'opId': row['op_id'], ...detail}),
      });
}

import 'dart:async';
import 'dart:convert';

import 'package:sqflite/sqflite.dart';

import '../../data/whatsapp/reminder_obsolescence.dart';
import '../../data/whatsapp/whatsapp_service.dart';
import '../../services/messaging/gateway_models.dart';
import '../api_server.dart';
import '../permissions.dart';
import '../wa_dispatcher.dart';
import '../wa_gateway.dart';
import 'domain_support.dart';

Future<Map<String, Object?>?> _subscriber(Database db, String id) async {
  final rows = await db.query('subscribers',
      where: 'id = ? OR portal_subscription_id = ?',
      whereArgs: [id, id],
      limit: 1);
  return rows.isEmpty ? null : rows.first;
}

/// يترجم أخطاء عقد البوابة إلى أخطاء API صريحة. null = خطأ غير معروف يُعاد رفعه.
ApiError? _gatewayError(Object error) {
  if (error is GatewayNotConfigured) {
    return const ApiError(503, 'gateway_not_configured',
        'بوابة MILANO Connect غير مهيأة على السيرفر');
  }
  if (error is GatewayInsecureUrl) {
    return const ApiError(503, 'gateway_insecure',
        'عنوان البوابة يجب أن يكون HTTPS أو شبكة محلية خاصة');
  }
  if (error is GatewayOffline) {
    return const ApiError(
        503, 'gateway_offline', 'تعذّر الوصول إلى بوابة MILANO Connect');
  }
  if (error is GatewayAuthFailed) {
    return const ApiError(
        502, 'gateway_auth', 'مفتاح البوابة غير صالح؛ يلزم إعادة الربط');
  }
  if (error is GatewayConflict) {
    return ApiError(
        409, 'gateway_conflict', 'تعارض في البوابة: ${error.message}'.trim());
  }
  if (error is GatewayInvalid) {
    return ApiError(422, 'gateway_invalid',
        'البوابة رفضت الرسالة: ${error.message}'.trim());
  }
  if (error is GatewayPaused) {
    return const ApiError(409, 'gateway_paused', 'إرسال البوابة موقوف مؤقتاً');
  }
  if (error is GatewayWaUnavailable) {
    return const ApiError(
        503, 'gateway_unavailable', 'جلسة واتساب غير متصلة على البوابة');
  }
  if (error is GatewayServerError) {
    return const ApiError(502, 'gateway_error', 'خطأ من بوابة MILANO Connect');
  }
  if (error is TimeoutException) {
    return const ApiError(
        503, 'gateway_timeout', 'لم ترد البوابة ضمن المهلة؛ المصير غامض');
  }
  return null;
}

/// رسالة مجهزة من جسم طلب: نتيجة الفحوص المشتركة بين المسار المفرد والدفعة.
class _PreparedWa {
  const _PreparedWa({
    required this.opId,
    required this.idempotencyKey,
    required this.kind,
    required this.scheduledAt,
    required this.expiresAt,
    required this.message,
  });

  final String opId;
  final String idempotencyKey;
  final String kind;
  final DateTime scheduledAt;
  final DateTime expiresAt;
  final OutgoingMessage message;
}

/// يبني `OutgoingMessage` من الجسم بلا أي كتابة:
/// - الهاتف يُقرأ من المشترك ولا يُقبل من العميل،
/// - المراجعة من `wa_revisions`،
/// - معرّف العملية مشتق من (الجهاز، مفتاح التكرار) فلا يُقبل من العميل.
Future<_PreparedWa> _prepareOutgoing(
  DomainServices services,
  ApiRequestContext ctx,
  Map<String, Object?> body, {
  required String idempotencyKey,
}) async {
  const allowed = {
    'subscriberId',
    'eventType',
    'text',
    'kind',
    'ruleId',
    'eventId',
    'scheduledAt',
    'expiresAt',
    'maxDataAgeMinutes',
    'requiresPortalData',
    'dryRun',
  };
  final unknown = body.keys.where((name) => !allowed.contains(name)).toList();
  if (unknown.isNotEmpty) {
    throw ApiError.badRequest('حقول غير مدعومة: ${unknown.join(', ')}');
  }
  final subscriberId = ctx.requireString(body, 'subscriberId');
  final eventType = ctx.requireString(body, 'eventType');
  final text = ctx.requireString(body, 'text');
  final kind = ctx.optionalString(body, 'kind') ?? 'reminder';
  if (kind != 'reminder' && kind != 'operation') {
    throw ApiError.badRequest('الحقل "kind" يجب أن يكون reminder أو operation');
  }
  final scheduledAt = optionalDate(body, 'scheduledAt') ?? services.clock();
  final expiresAt = optionalDate(body, 'expiresAt');
  if (expiresAt == null || !expiresAt.isAfter(scheduledAt)) {
    throw ApiError.badRequest(
        'الحقل "expiresAt" مطلوب ويجب أن يكون بعد موعد الإرسال');
  }
  final dryRunRaw = body['dryRun'];
  if (dryRunRaw != null && dryRunRaw is! bool) {
    throw ApiError.badRequest('الحقل "dryRun" يجب أن يكون true أو false');
  }
  final dryRun = dryRunRaw == true;
  final requiresRaw = body['requiresPortalData'];
  if (requiresRaw != null && requiresRaw is! bool) {
    throw ApiError.badRequest(
        'الحقل "requiresPortalData" يجب أن يكون true أو false');
  }
  final maxAgeRaw = body['maxDataAgeMinutes'];
  if (maxAgeRaw != null &&
      (maxAgeRaw is! int || maxAgeRaw <= 0 || maxAgeRaw > 10080)) {
    throw ApiError.badRequest(
        'الحقل "maxDataAgeMinutes" يجب أن يكون رقماً بين 1 و10080');
  }

  final subscriber = await _subscriber(services.db, subscriberId);
  if (subscriber == null) {
    throw ApiError.notFound('المشترك غير موجود');
  }
  final phone = '${subscriber['phone'] ?? ''}'.trim();
  if (phone.isEmpty) {
    throw ApiError.badRequest('لا يوجد رقم هاتف مسجّل لهذا المشترك');
  }
  final revisionRows = await services.db.query('wa_revisions',
      where: 'subscriber_id = ?', whereArgs: [subscriberId], limit: 1);
  if (revisionRows.isEmpty) {
    throw const ApiError(409, 'subscriber_not_synced',
        'لا توجد مراجعة مزامنة لهذا المشترك عند البوابة');
  }
  final revision = revisionRows.first;
  final sourceAt =
      DateTime.tryParse('${revision['at'] ?? ''}') ?? services.clock();

  final opId = await ApiOperationId.derive(
      deviceId: ctx.requireAuth.deviceId, idempotencyKey: idempotencyKey);
  final message = OutgoingMessage(
    idempotencyKey: dryRun ? 'dry:$opId' : opId,
    subscriberId: subscriberId,
    phone: phone,
    text: text,
    eventType: eventType,
    ruleId: ctx.optionalString(body, 'ruleId') ?? 'central',
    eventId: ctx.optionalString(body, 'eventId') ?? 'evt_$opId',
    scheduledAt: scheduledAt,
    expiresAt: expiresAt,
    sourceUpdatedAt: sourceAt,
    subscriberRevision: ((revision['rev'] as num?) ?? 0).toInt(),
    validationRequired: true,
    dryRun: dryRun,
    maxDataAgeMinutes: (maxAgeRaw as int?) ?? 720,
    requiresPortalData: requiresRaw == true,
  );
  final violation = message.violation;
  if (violation != null) {
    throw ApiError.badRequest(violation);
  }
  return _PreparedWa(
    opId: opId,
    idempotencyKey: message.idempotencyKey,
    kind: kind,
    scheduledAt: scheduledAt,
    expiresAt: expiresAt,
    message: message,
  );
}

/// مسارات CS5/CS2 المركزية للواتساب فوق عقد البوابة الموثق:
/// - تجهيز رسالة `OutgoingMessage` (الهاتف يُقرأ من المشترك ولا يُقبل من العميل)،
/// - إرسال رسالة من الطابور باحترام الموافقة والإيقاف الطارئ وساعات الهدوء،
/// - إلغاء تذكيرات قديمة وإعادة محاولة فشل مؤكد.
/// لا يوجد أي إرسال حقيقي في الاختبارات؛ البوابة تُحقن.
List<ApiRoute> waDispatchRoutes(DomainServices services) {
  WhatsappService service() =>
      WhatsappService(db: services.db, now: services.clock);

  WaGateway requireGateway() {
    final gateway = services.gateway;
    if (gateway == null) {
      throw const ApiError(503, 'gateway_not_configured',
          'بوابة MILANO Connect غير مهيأة على السيرفر');
    }
    return gateway;
  }

  return [
    ApiRoute(
      method: 'POST',
      path: '/api/v1/messaging/messages',
      permission: Permission.messagingWrite,
      idempotent: true,
      handler: (ctx) async {
        final body = ctx.requireObjectBody();
        final prepared = await _prepareOutgoing(
          services,
          ctx,
          body,
          idempotencyKey: requireIdempotencyKey(ctx),
        );
        try {
          final outcome = await service().enqueuePrepared(
            opId: prepared.opId,
            subscriberId: prepared.message.subscriberId,
            kind: prepared.kind,
            eventType: prepared.message.eventType,
            payload: prepared.message.toJson(),
            scheduledAt: prepared.scheduledAt,
            expiresAt: prepared.expiresAt,
            businessKey: prepared.idempotencyKey,
          );
          return ApiResult(200, {
            'opId': prepared.opId,
            'idempotencyKey': prepared.idempotencyKey,
            'created': outcome.created,
            'scheduledAt': prepared.scheduledAt.toUtc().toIso8601String(),
            'expiresAt': prepared.expiresAt.toUtc().toIso8601String(),
            'dryRun': prepared.message.dryRun,
          });
        } on StateError catch (error) {
          throw ApiError(409, 'consent_required', '${error.message}');
        }
      },
    ),
    ApiRoute(
      method: 'POST',
      path: '/api/v1/messaging/messages/batch',
      permission: Permission.messagingWrite,
      idempotent: true,
      handler: (ctx) async {
        final body = ctx.requireObjectBody();
        final raw = body['messages'];
        if (raw is! List || raw.isEmpty || raw.length > 200) {
          throw ApiError.badRequest(
              'الحقل "messages" مطلوب ويجب أن يكون قائمة من 1 إلى 200');
        }
        final items = <Map<String, Object?>>[];
        for (var i = 0; i < raw.length; i++) {
          final item = raw[i];
          if (item is! Map) {
            throw ApiError.badRequest('العنصر $i يجب أن يكون كائناً');
          }
          items.add(Map<String, Object?>.from(item));
        }
        // تحقق كامل قبل أي كتابة: دفعة فيها عنصر خاطئ لا تنشئ شيئاً.
        final prepared = <_PreparedWa>[];
        for (var i = 0; i < items.length; i++) {
          final item = items[i];
          final key = '${item['idempotencyKey'] ?? ''}'.trim();
          if (key.isEmpty) {
            throw ApiError.badRequest(
                'العنصر $i: الحقل "idempotencyKey" مطلوب');
          }
          final fields = Map<String, Object?>.from(item)
            ..remove('idempotencyKey');
          try {
            prepared.add(await _prepareOutgoing(services, ctx, fields,
                idempotencyKey: key));
          } on ApiError catch (error) {
            throw ApiError(
                error.status, error.code, 'العنصر $i: ${error.message}');
          }
        }
        final results = <Map<String, Object?>>[];
        for (final entry in prepared) {
          try {
            final outcome = await service().enqueuePrepared(
              opId: entry.opId,
              subscriberId: entry.message.subscriberId,
              kind: entry.kind,
              eventType: entry.message.eventType,
              payload: entry.message.toJson(),
              scheduledAt: entry.scheduledAt,
              expiresAt: entry.expiresAt,
              businessKey: entry.idempotencyKey,
            );
            results.add({
              'opId': entry.opId,
              'idempotencyKey': entry.idempotencyKey,
              'created': outcome.created,
            });
          } on StateError catch (error) {
            results.add({
              'opId': entry.opId,
              'idempotencyKey': entry.idempotencyKey,
              'created': false,
              'error': '${error.message}',
            });
          }
        }
        return ApiResult(200, {
          'results': results,
          'created': results.where((r) => r['created'] == true).length,
          'duplicates': results
              .where((r) => r['created'] == false && !r.containsKey('error'))
              .length,
          'rejected': results.where((r) => r.containsKey('error')).length,
        });
      },
    ),
    ApiRoute(
      method: 'POST',
      path: '/api/v1/messaging/outbox/:opId/send',
      permission: Permission.messagingControl,
      idempotent: true,
      handler: (ctx) async {
        if (!services.primary) {
          // الاحتياطي لا يرسل أبداً؛ التحويل يدوي بعد إثبات عزل الرئيسي.
          throw const ApiError(409, 'backup_role',
              'هذه الحاسبة احتياطية؛ الإرسال من السيرفر الرئيسي فقط');
        }
        final gateway = requireGateway();
        final opId = (ctx.pathParams['opId'] ?? '').trim();
        if (opId.isEmpty) throw ApiError.badRequest('معرّف العملية مطلوب');
        final wa = service();
        final obsolete =
            await ReminderObsolescence.reasonFor(services.db, opId);
        if (obsolete != null) {
          if (obsolete != ReminderObsolescence.unverifiable) {
            try {
              await wa.cancelOutbox(opId, reason: obsolete);
            } on StateError {
              // أُرسلت أو أُنهيت سابقاً: لا نغيّر نتيجتها.
            }
          }
          throw ApiError(409, 'reminder_obsolete',
              'التذكير لم يعد صالحاً للإرسال ($obsolete)');
        }
        final claimed = await wa.claimForSend(opId);
        if (claimed == null) {
          final row = await wa.outboxItem(opId);
          if (row == null)
            throw ApiError.notFound('رسالة غير موجودة في الطابور');
          throw ApiError(
              409,
              'not_sendable',
              'الرسالة غير قابلة للإرسال الآن (الحالة: ${row.status ?? 'unknown'}؛ '
                  'قد يكون الإيقاف الطارئ أو ساعات الهدوء أو موعداً لم يحن)');
        }

        OutgoingMessage message;
        try {
          final decoded = jsonDecode(claimed.payloadJson);
          if (decoded is! Map) throw const FormatException('payload');
          message =
              OutgoingMessage.fromJson(Map<String, dynamic>.from(decoded));
        } catch (_) {
          await wa.requeueForRetry(opId, reason: 'invalid_payload');
          throw const ApiError(422, 'invalid_payload',
              'حمولة الرسالة ليست عقد OutgoingMessage صالحاً');
        }

        final subscriber = await _subscriber(services.db, message.subscriberId);
        if (subscriber == null ||
            !WaDispatcher.samePhone(
                '${subscriber['phone'] ?? ''}', message.phone)) {
          await wa.requeueForRetry(opId, reason: 'phone_mismatch');
          throw const ApiError(409, 'phone_mismatch',
              'رقم هاتف الرسالة لا يطابق المشترك الحالي');
        }
        final blocked = await wa.sendBlockReason(
            message.subscriberId, message.eventType);
        if (blocked != null) {
          await wa.requeueForRetry(opId, reason: blocked);
          throw ApiError(
              409,
              blocked,
              blocked == WhatsappService.typeDisabled
                  ? 'هذا النوع من الرسائل متوقف من الإعدادات'
                  : 'لا موافقة صريحة على هذا النوع من رسائل الواتساب لهذا المشترك');
        }
        final sendMode = await wa.stateValue(WhatsappService.sendModeKey);
        if (sendMode == 'off') {
          await wa.requeueForRetry(opId, reason: 'sending_off');
          throw const ApiError(
              409, 'sending_off', 'الإرسال متوقف من الإعدادات');
        }
        if (sendMode == 'dryRun' && !message.dryRun) {
          await wa.requeueForRetry(opId, reason: 'dry_run_mode');
          throw const ApiError(
              409, 'dry_run_mode', 'وضع المحاكاة مفعّل؛ لا تُرسل رسالة حقيقية');
        }

        WaGatewayAck ack;
        try {
          ack = await gateway.enqueue(message);
        } catch (error) {
          await wa.requeueForRetry(opId, reason: error.runtimeType.toString());
          final mapped = _gatewayError(error);
          if (mapped != null) throw mapped;
          rethrow;
        }
        await wa.markAccepted(opId,
            gatewayId: ack.gatewayId ?? '', gatewayStatus: ack.status);
        return ApiResult(200, {
          'opId': opId,
          'accepted': true,
          'duplicate': ack.duplicate,
          'gatewayId': ack.gatewayId,
          'gatewayStatus': ack.status,
          // الاستلام ليس دليلاً على التسليم.
          'delivered': false,
        });
      },
    ),
    ApiRoute(
      method: 'POST',
      path: '/api/v1/messaging/outbox/:opId/retry',
      permission: Permission.messagingControl,
      idempotent: true,
      handler: (ctx) async {
        final opId = (ctx.pathParams['opId'] ?? '').trim();
        if (opId.isEmpty) throw ApiError.badRequest('معرّف العملية مطلوب');
        try {
          await service().retryFailedManually(opId);
        } on StateError catch (error) {
          throw ApiError(409, 'not_retryable', '${error.message}');
        }
        return ApiResult(200, {'opId': opId, 'status': 'queued'});
      },
    ),
    ApiRoute(
      method: 'POST',
      path: '/api/v1/messaging/outbox/:opId/cancel',
      permission: Permission.messagingControl,
      idempotent: true,
      handler: (ctx) async {
        final opId = (ctx.pathParams['opId'] ?? '').trim();
        if (opId.isEmpty) throw ApiError.badRequest('معرّف العملية مطلوب');
        final body =
            ctx.body == null ? <String, Object?>{} : ctx.requireObjectBody();
        final reason = ctx.optionalString(body, 'reason') ?? 'api_cancel';
        try {
          await service().cancelOutbox(opId, reason: reason);
        } on StateError catch (error) {
          throw ApiError(409, 'not_cancellable', '${error.message}');
        }
        return ApiResult(200, {'opId': opId, 'status': 'cancelled'});
      },
    ),
    ApiRoute(
      method: 'POST',
      path: '/api/v1/messaging/cancel-stale',
      permission: Permission.messagingControl,
      idempotent: true,
      handler: (ctx) async {
        final body = ctx.requireObjectBody();
        final subscriberId = ctx.requireString(body, 'subscriberId');
        final reason = ctx.requireString(body, 'reason');
        final rawTypes = body['eventTypes'];
        if (rawTypes is! List || rawTypes.isEmpty || rawTypes.length > 50) {
          throw ApiError.badRequest(
              'الحقل "eventTypes" مطلوب ويجب أن يكون قائمة غير فارغة (حتى 50)');
        }
        final eventTypes = <String>{};
        for (final item in rawTypes) {
          if (item is! String || item.trim().isEmpty) {
            throw ApiError.badRequest(
                'كل نوع في "eventTypes" يجب أن يكون نصاً');
          }
          eventTypes.add(item.trim());
        }
        final cancelled = await service().cancelStaleReminders(
          subscriberId: subscriberId,
          eventTypes: eventTypes,
          reason: reason,
        );
        return ApiResult(200, {
          'subscriberId': subscriberId,
          'cancelled': cancelled,
        });
      },
    ),
  ];
}

import 'dart:convert';

import '../../data/models/whatsapp_rows.dart';
import '../../data/whatsapp/whatsapp_service.dart';
import '../../services/messaging/gateway_models.dart';
import '../api_server.dart';
import '../permissions.dart';
import 'domain_support.dart';

Map<String, Object?> _outboxJson(WaOutboxRow row) {
  Object? payload;
  var payloadValid = true;
  try {
    payload = jsonDecode(row.payloadJson);
  } catch (_) {
    payloadValid = false;
  }
  return {
    'opId': row.opId,
    'kind': row.kind,
    'status': row.status,
    'rejected': row.rejected,
    'error': row.error,
    'createdAt': row.createdAt,
    if (payloadValid) 'payload': payload,
    if (!payloadValid) 'payloadInvalid': true,
  };
}

bool _boolQuery(ApiRequestContext ctx, String key, {required bool fallback}) {
  final raw = (ctx.query[key] ?? '').trim().toLowerCase();
  if (raw.isEmpty) return fallback;
  if (raw == 'true' || raw == '1') return true;
  if (raw == 'false' || raw == '0') return false;
  throw ApiError.badRequest('القيمة "$key" يجب أن تكون true أو false');
}

/// مسارات الواتساب على الـAPI المركزي: قراءة الطابور والموافقة والحالة،
/// وتغيير الموافقة والإيقاف الطارئ وساعات الهدوء. لا إرسال شبكي من هنا.
List<ApiRoute> messagingRoutes(DomainServices services) {
  WhatsappService service() =>
      WhatsappService(db: services.db, now: services.clock);

  return [
    ApiRoute(
      method: 'GET',
      path: '/api/v1/messaging/consent/:subscriberId',
      permission: Permission.messagingRead,
      handler: (ctx) async {
        final id = (ctx.pathParams['subscriberId'] ?? '').trim();
        if (id.isEmpty) throw ApiError.badRequest('معرّف المشترك مطلوب');
        final consent = await service().consentOf(id);
        return ApiResult(200, {
          'subscriberId': id,
          'status': consent?.status ?? 'unknown',
          'at': consent?.at,
          'source': consent?.source,
          // null = كل الأنواع.
          'types': consent?.typesJson == null
              ? null
              : jsonDecode(consent!.typesJson!),
        });
      },
    ),
    ApiRoute(
      method: 'PUT',
      path: '/api/v1/messaging/consent/:subscriberId',
      permission: Permission.messagingWrite,
      idempotent: true,
      handler: (ctx) async {
        final id = (ctx.pathParams['subscriberId'] ?? '').trim();
        if (id.isEmpty) throw ApiError.badRequest('معرّف المشترك مطلوب');
        final body = ctx.requireObjectBody();
        final raw = ctx.requireString(body, 'status');
        WaConsent? consent;
        for (final value in WaConsent.values) {
          if (value.name == raw) {
            consent = value;
            break;
          }
        }
        if (consent == null) {
          throw ApiError.badRequest(
              'الحقل "status" يجب أن يكون أحد: ${WaConsent.values.map((v) => v.name).join(', ')}');
        }
        final source = ctx.optionalString(body, 'source') ?? 'api';
        Set<String>? types;
        final rawTypes = body['types'];
        if (rawTypes != null) {
          if (rawTypes is! List ||
              rawTypes.any((t) => !consentableEventTypes.contains(t))) {
            throw ApiError.badRequest(
                'الحقل "types" يجب أن يكون قائمة من أنواع الرسائل المعروفة');
          }
          types = rawTypes.cast<String>().toSet();
        }
        final wa = service();
        await wa.setConsent(id, consent, source: source, types: types);
        final requeued = consent == WaConsent.optedIn
            ? await wa.requeueHeldForConsent(id)
            : 0;
        return ApiResult(200, {
          'subscriberId': id,
          'status': consent.name,
          'source': source,
          'types': types == null ? null : (types.toList()..sort()),
          if (requeued > 0) 'requeued': requeued,
        });
      },
    ),
    ApiRoute(
      method: 'GET',
      path: '/api/v1/messaging/types',
      permission: Permission.messagingRead,
      handler: (ctx) async {
        final disabled = await service().disabledTypes();
        return ApiResult(200, {
          'items': [
            for (final type in consentableEventTypes.toList()..sort())
              {'eventType': type, 'enabled': !disabled.contains(type)}
          ],
        });
      },
    ),
    ApiRoute(
      method: 'PUT',
      path: '/api/v1/messaging/types/:eventType',
      permission: Permission.settingsWrite,
      idempotent: true,
      handler: (ctx) async {
        final type = (ctx.pathParams['eventType'] ?? '').trim();
        if (!consentableEventTypes.contains(type)) {
          throw ApiError.notFound('نوع رسالة غير معروف');
        }
        final enabled = ctx.requireObjectBody()['enabled'];
        if (enabled is! bool) {
          throw ApiError.badRequest(
              'الحقل "enabled" مطلوب ويجب أن يكون true أو false');
        }
        await service().setTypeEnabled(type, enabled);
        return ApiResult(200, {'eventType': type, 'enabled': enabled});
      },
    ),
    ApiRoute(
      method: 'GET',
      path: '/api/v1/messaging/outbox',
      permission: Permission.messagingMonitor,
      handler: (ctx) async {
        final limit = queryInt(ctx, 'limit', fallback: 50, min: 1, max: 200);
        final offset =
            queryInt(ctx, 'offset', fallback: 0, min: 0, max: 1 << 30);
        final pending = _boolQuery(ctx, 'pending', fallback: true);
        final page = await service()
            .outboxPage(onlyPending: pending, limit: limit, offset: offset);
        return ApiResult(200, {
          'items': [for (final row in page.items) _outboxJson(row)],
          'total': page.total,
          'pending': pending,
          'limit': limit,
          'offset': offset,
        });
      },
    ),
    ApiRoute(
      method: 'GET',
      path: '/api/v1/messaging/outbox/:opId',
      permission: Permission.messagingMonitor,
      handler: (ctx) async {
        final opId = (ctx.pathParams['opId'] ?? '').trim();
        if (opId.isEmpty) throw ApiError.badRequest('معرّف العملية مطلوب');
        final row = await service().outboxItem(opId);
        if (row == null) throw ApiError.notFound('رسالة غير موجودة في الطابور');
        return ApiResult(200, _outboxJson(row));
      },
    ),
    ApiRoute(
      method: 'GET',
      path: '/api/v1/messaging/state',
      permission: Permission.messagingMonitor,
      handler: (ctx) async {
        final wa = service();
        return ApiResult(200, {
          'emergencyStop': await wa.stateValue(WhatsappService.emergencyStopKey),
          'quietHours': await wa.stateValue(WhatsappService.quietHoursKey),
          'sendMode': await wa.stateValue(WhatsappService.sendModeKey),
        });
      },
    ),
    ApiRoute(
      method: 'POST',
      path: '/api/v1/messaging/emergency-stop',
      permission: Permission.messagingControl,
      idempotent: true,
      handler: (ctx) async {
        final body = ctx.requireObjectBody();
        final active = body['active'];
        if (active is! bool) {
          throw ApiError.badRequest('الحقل "active" مطلوب ويجب أن يكون true أو false');
        }
        // أي مرسِل يستطيع الإيقاف؛ رفع الإيقاف قرار إعدادات.
        if (!active && !ctx.requireAuth.can(Permission.settingsWrite)) {
          throw ApiError.forbidden();
        }
        final wa = service();
        if (active) {
          await wa.activateEmergencyStop(ctx.optionalString(body, 'reason') ?? 'api');
        } else {
          await wa.clearEmergencyStop();
        }
        return ApiResult(200, {
          'active': active,
          'state': await wa.stateValue(WhatsappService.emergencyStopKey),
        });
      },
    ),
    ApiRoute(
      method: 'PUT',
      path: '/api/v1/messaging/quiet-hours',
      permission: Permission.settingsWrite,
      idempotent: true,
      handler: (ctx) async {
        final body = ctx.requireObjectBody();
        final enabled = body['enabled'];
        if (enabled is! bool) {
          throw ApiError.badRequest('الحقل "enabled" مطلوب ويجب أن يكون true أو false');
        }
        int minute(String key) {
          final value = body[key];
          if (value is! num || value != value.roundToDouble()) {
            throw ApiError.badRequest('الحقل "$key" يجب أن يكون دقيقة صحيحة');
          }
          final minutes = value.toInt();
          if (minutes < 0 || minutes > 1439) {
            throw ApiError.badRequest('الحقل "$key" يجب أن بين 0 و1439');
          }
          return minutes;
        }

        final wa = service();
        await wa.setQuietHours(
            enabled: enabled, startMinute: minute('start'), endMinute: minute('end'));
        final quiet = await wa.quietHours();
        return ApiResult(200, {
          'enabled': quiet.enabled,
          'start': quiet.start,
          'end': quiet.end,
        });
      },
    ),

    // ───────── القوالب ─────────

    ApiRoute(
      method: 'GET',
      path: '/api/v1/messaging/templates',
      permission: Permission.messagingRead,
      handler: (ctx) async {
        final wa = service();
        final active = {
          for (final row in await wa.activeTemplates())
            row.eventType: row.variantId
        };
        return ApiResult(200, {
          'items': [
            for (final row in await wa.templates())
              {
                'eventType': row.eventType,
                'variantId': row.variantId,
                'name': row.name,
                'text': row.templateText,
                'active': active[row.eventType] == row.variantId,
              }
          ],
        });
      },
    ),
    ApiRoute(
      method: 'PUT',
      path: '/api/v1/messaging/templates/:eventType/:variantId',
      permission: Permission.messagingWrite,
      idempotent: true,
      handler: (ctx) async {
        final eventType = (ctx.pathParams['eventType'] ?? '').trim();
        final variantId = (ctx.pathParams['variantId'] ?? '').trim();
        if (eventType.isEmpty || variantId.isEmpty) {
          throw ApiError.badRequest('نوع الحدث ومعرّف النسخة مطلوبان');
        }
        final body = ctx.requireObjectBody();
        final text = ctx.requireString(body, 'text');
        if (text.length > 4000) {
          throw ApiError.badRequest('نص القالب أطول من الحد المسموح');
        }
        final name = ctx.optionalString(body, 'name');
        await service().putTemplate(eventType, variantId, text, name: name);
        return ApiResult(200, {
          'eventType': eventType,
          'variantId': variantId,
          'name': name,
        });
      },
    ),
    ApiRoute(
      method: 'POST',
      path: '/api/v1/messaging/templates/:eventType/active',
      permission: Permission.messagingWrite,
      idempotent: true,
      handler: (ctx) async {
        final eventType = (ctx.pathParams['eventType'] ?? '').trim();
        if (eventType.isEmpty) throw ApiError.badRequest('نوع الحدث مطلوب');
        final body = ctx.requireObjectBody();
        final variantId = ctx.requireString(body, 'variantId');
        final wa = service();
        if (!await wa.hasTemplate(eventType, variantId)) {
          throw ApiError.notFound('نسخة القالب غير موجودة');
        }
        await wa.setActiveTemplate(eventType, variantId);
        return ApiResult(200, {
          'eventType': eventType,
          'variantId': variantId,
        });
      },
    ),

    // ───────── إدارة المواعيد ─────────

    ApiRoute(
      method: 'PATCH',
      path: '/api/v1/messaging/outbox/:opId/schedule',
      permission: Permission.messagingControl,
      idempotent: true,
      handler: (ctx) async {
        final opId = (ctx.pathParams['opId'] ?? '').trim();
        if (opId.isEmpty) throw ApiError.badRequest('معرّف العملية مطلوب');
        final body = ctx.requireObjectBody();
        final scheduledAt = optionalDate(body, 'scheduledAt');
        if (scheduledAt == null) {
          throw ApiError.badRequest('الحقل "scheduledAt" مطلوب');
        }
        final expiresAt = optionalDate(body, 'expiresAt');
        try {
          final row = await service()
              .rescheduleOutbox(opId, scheduledAt: scheduledAt, expiresAt: expiresAt);
          return ApiResult(200, {
            'opId': row.opId,
            'status': row.status,
            'scheduledAt': row.scheduledAt,
            'expiresAt': row.expiresAt,
          });
        } on StateError catch (error) {
          throw ApiError(409, 'not_reschedulable', '${error.message}');
        } on ArgumentError catch (error) {
          throw ApiError.badRequest('${error.message}');
        }
      },
    ),
  ];
}

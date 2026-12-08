import 'dart:convert';

import '../../data/models/whatsapp_rows.dart';
import '../../data/whatsapp/whatsapp_service.dart';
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
        await service().setConsent(id, consent, source: source);
        return ApiResult(200, {
          'subscriberId': id,
          'status': consent.name,
          'source': source,
        });
      },
    ),
    ApiRoute(
      method: 'GET',
      path: '/api/v1/messaging/outbox',
      permission: Permission.messagingRead,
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
      permission: Permission.messagingRead,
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
      permission: Permission.messagingRead,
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
      permission: Permission.messagingWrite,
      idempotent: true,
      handler: (ctx) async {
        final body = ctx.requireObjectBody();
        final active = body['active'];
        if (active is! bool) {
          throw ApiError.badRequest('الحقل "active" مطلوب ويجب أن يكون true أو false');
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
      permission: Permission.messagingWrite,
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
  ];
}

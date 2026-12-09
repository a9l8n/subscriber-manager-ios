import '../api_server.dart';
import '../permissions.dart';
import '../wa_dispatcher.dart';
import 'domain_support.dart';

/// مسارات التحكم بخدمة الجدولة الخلفية للواتساب (تشغيل/إيقاف/دورة يدوية).
///
/// الخدمة نفسها معطّلة افتراضياً؛ هذه المسارات تفحص الحالة وتغيّرها صراحةً.
/// لا تحوي أي مسار لتعطيل الإيقاف الطارئ أو ساعات الهدوء أو الموافقة.
List<ApiRoute> dispatchRoutes(DomainServices services) {
  final dispatcher = services.dispatcher;
  if (dispatcher == null) return const [];

  Future<Map<String, Object?>> state() async => {
        'enabled': await dispatcher.enabled(),
        'running': dispatcher.isRunning,
        'intervalSeconds': dispatcher.interval.inSeconds,
        'primary': dispatcher.primary,
        'gatewayConfigured': dispatcher.gateway != null,
        'lastTick': await dispatcher.stateValue(WaDispatcher.lastTickKey),
      };

  return [
    ApiRoute(
      method: 'GET',
      path: '/api/v1/messaging/dispatcher',
      permission: Permission.messagingMonitor,
      handler: (ctx) async => ApiResult(200, await state()),
    ),
    ApiRoute(
      method: 'PUT',
      path: '/api/v1/messaging/dispatcher',
      permission: Permission.settingsWrite,
      idempotent: true,
      handler: (ctx) async {
        final body = ctx.requireObjectBody();
        final enabled = body['enabled'];
        if (enabled is! bool) {
          throw ApiError.badRequest(
              'الحقل "enabled" مطلوب ويجب أن يكون true أو false');
        }
        await dispatcher.setEnabled(enabled);
        if (enabled) {
          // لا استصلاح هنا: قد يكون إرسال جارٍ في هذه اللحظة؛ الاستصلاح عند بدء السيرفر فقط.
          await dispatcher.start(recover: false);
        } else {
          await dispatcher.stop();
        }
        return ApiResult(200, await state());
      },
    ),
    ApiRoute(
      method: 'POST',
      path: '/api/v1/messaging/dispatcher/tick',
      permission: Permission.settingsWrite,
      idempotent: true,
      handler: (ctx) async {
        final report = await dispatcher.tick(force: true);
        return ApiResult(200, report.toJson());
      },
    ),
  ];
}

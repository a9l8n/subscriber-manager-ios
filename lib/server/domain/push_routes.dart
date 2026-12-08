import '../api_server.dart';
import '../permissions.dart';
import '../push/push_service.dart';
import 'domain_support.dart';

/// تسجيل رمز الإشعارات للجهاز المصادَق نفسه فقط، وإعدادات الفئات.
List<ApiRoute> pushRoutes(DomainServices services) {
  PushService service() =>
      PushService(db: services.db, clock: services.clock);

  return [
    ApiRoute(
      method: 'PUT',
      path: '/api/v1/push/token',
      // أي جهاز مقترن يسجّل رمزه هو.
      handler: (ctx) async {
        final body = ctx.requireObjectBody();
        final token = ctx.requireString(body, 'token').trim();
        if (token.length > 4096) throw ApiError.badRequest('الرمز طويل جداً');
        await service().register(ctx.requireAuth.deviceId, token);
        return const ApiResult(200, {'registered': true});
      },
    ),
    ApiRoute(
      method: 'DELETE',
      path: '/api/v1/push/token',
      handler: (ctx) async {
        await service().unregister(ctx.requireAuth.deviceId);
        return const ApiResult(200, {'registered': false});
      },
    ),
    ApiRoute(
      method: 'GET',
      path: '/api/v1/push/categories',
      permission: Permission.settingsRead,
      handler: (ctx) async {
        final off = await service().disabledCategories();
        return ApiResult(200, {
          'items': [
            for (final category in PushCategory.values)
              {
                'category': category.wireName,
                'enabled': !off.contains(category.wireName),
              }
          ],
        });
      },
    ),
    ApiRoute(
      method: 'PUT',
      path: '/api/v1/push/categories/:category',
      permission: Permission.settingsWrite,
      idempotent: true,
      handler: (ctx) async {
        final category = PushCategory.tryParse(ctx.pathParams['category']);
        if (category == null) throw ApiError.notFound('فئة غير معروفة');
        final enabled = ctx.requireObjectBody()['enabled'];
        if (enabled is! bool) {
          throw ApiError.badRequest(
              'الحقل "enabled" مطلوب ويجب أن يكون true أو false');
        }
        await service().setCategoryEnabled(category, enabled);
        return ApiResult(200,
            {'category': category.wireName, 'enabled': enabled});
      },
    ),
  ];
}

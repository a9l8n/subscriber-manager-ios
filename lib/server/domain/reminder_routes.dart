import '../../services/messaging/rules_engine.dart';
import '../api_server.dart';
import '../permissions.dart';
import '../reminder_generator.dart';
import 'domain_support.dart';

/// إعداد ومعاينة التذكيرات المولّدة على السيرفر. لا إرسال من هنا.
List<ApiRoute> reminderRoutes(DomainServices services) {
  ReminderGenerator generator() =>
      ReminderGenerator(db: services.db, clock: services.clock);

  return [
    ApiRoute(
      method: 'GET',
      path: '/api/v1/messaging/reminders',
      permission: Permission.messagingRead,
      handler: (ctx) async {
        final reminders = generator();
        final rules = await reminders.rules();
        return ApiResult(200, {
          'enabled': await reminders.enabled(),
          'rules': [
            for (final type in [
              ...ReminderGenerator.timedTypes,
              ...ReminderGenerator.operationTypes,
              ...ReminderGenerator.renewalTypes
            ])
              rules[type]!.toJson()
          ],
        });
      },
    ),
    ApiRoute(
      method: 'PUT',
      path: '/api/v1/messaging/reminders',
      permission: Permission.settingsWrite,
      idempotent: true,
      handler: (ctx) async {
        final enabled = ctx.requireObjectBody()['enabled'];
        if (enabled is! bool) {
          throw ApiError.badRequest(
              'الحقل "enabled" مطلوب ويجب أن يكون true أو false');
        }
        await generator().setEnabled(enabled);
        return ApiResult(200, {'enabled': enabled});
      },
    ),
    ApiRoute(
      method: 'PUT',
      path: '/api/v1/messaging/reminders/rules/:eventType',
      permission: Permission.settingsWrite,
      idempotent: true,
      handler: (ctx) async {
        final type = (ctx.pathParams['eventType'] ?? '').trim();
        if (!ReminderGenerator.timedTypes.contains(type) &&
            !ReminderGenerator.operationTypes.contains(type) &&
            !ReminderGenerator.renewalTypes.contains(type)) {
          throw ApiError.notFound('نوع تذكير غير معروف');
        }
        final body = ctx.requireObjectBody();
        const allowed = {
          'enabled',
          'mode',
          'sendAtMinutes',
          'days',
          'dedupeHours',
          'maxDataAgeMinutes',
          'minDebt',
        };
        final unknown = body.keys.where((k) => !allowed.contains(k)).toList();
        if (unknown.isNotEmpty) {
          throw ApiError.badRequest('حقول غير مدعومة: ${unknown.join(', ')}');
        }
        if (body.containsKey('enabled') && body['enabled'] is! bool) {
          throw ApiError.badRequest('الحقل "enabled" يجب أن يكون true أو false');
        }
        if (body.containsKey('mode') &&
            !RuleMode.values.any((m) => m.name == body['mode'])) {
          throw ApiError.badRequest('الحقل "mode" يجب أن يكون auto أو review أو off');
        }
        final reminders = generator();
        final current = (await reminders.rules())[type]!;
        final next = RuleConfig.fromJson(
            {...current.toJson(), ...body}.cast<String, dynamic>(),
            eventType: type);
        await reminders.putRule(next);
        return ApiResult(200, next.toJson());
      },
    ),
    ApiRoute(
      method: 'GET',
      path: '/api/v1/messaging/reminders/preview',
      permission: Permission.messagingRead,
      handler: (ctx) async {
        final limit = queryInt(ctx, 'limit', fallback: 50, min: 1, max: 200);
        final evaluation = await generator().evaluate(preview: true);
        final skipped = <String, int>{};
        for (final skip in evaluation.skipped) {
          skipped[skip.reason] = (skipped[skip.reason] ?? 0) + 1;
        }
        return ApiResult(200, {
          'total': evaluation.candidates.length,
          'items': [
            for (final c in evaluation.candidates.take(limit))
              {
                'subscriberId': c.message.subscriberId,
                'eventType': c.message.eventType,
                'text': c.message.text,
                'scheduledAt':
                    c.message.scheduledAt.toUtc().toIso8601String(),
                'needsReview': c.needsReview,
                'manualOnly': c.manualOnly,
              }
          ],
          'skipped': skipped,
        });
      },
    ),
  ];
}

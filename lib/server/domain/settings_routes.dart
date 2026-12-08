import 'dart:convert';

import '../../data/access/read_session.dart';
import '../../data/db/unit_of_work.dart';
import '../../data/import/legacy_field_policy.dart';
import '../../data/import/secret_scrubber.dart';
import '../../data/write/settings_write_repository.dart';
import '../api_server.dart';
import '../audit_log.dart';
import '../permissions.dart';
import 'domain_support.dart';
import 'settings_policy.dart';

/// هل تحوي القيمة مفتاحاً يشبه سرّاً في أي عمق؟
bool _containsSecretKey(Object? value) {
  if (value is Map) {
    for (final entry in value.entries) {
      if (LegacyFieldPolicy.isSecretKey('${entry.key}')) return true;
      if (_containsSecretKey(entry.value)) return true;
    }
    return false;
  }
  if (value is List) return value.any(_containsSecretKey);
  return false;
}

Object? _decode(String? valueJson) {
  if (valueJson == null) return null;
  try {
    return jsonDecode(valueJson);
  } on FormatException {
    return null;
  }
}

bool _invalid(String? valueJson) {
  if (valueJson == null) return true;
  try {
    jsonDecode(valueJson);
    return false;
  } on FormatException {
    return true;
  }
}

/// مسارات الإعدادات المركزية (CS2):
/// - التصنيف في [SettingsPolicy]؛ الأسرار والمفاتيح الداخلية لا تُعرض ولا تُكتب.
/// - المفاتيح الحساسة تتطلب `server.admin` فوق `settings.read/write`.
/// - الكتابة بقفل إصدار (`expectedRevision`) + تدقيق بلا أي قيمة.
List<ApiRoute> settingsRoutes(DomainServices services) {
  bool canAdmin(ApiRequestContext ctx) =>
      ctx.requireAuth.can(Permission.serverAdmin);

  Map<String, Object?> entryJson(
    Map<String, Object?> row, {
    required bool includeValue,
    required bool admin,
    required bool canWrite,
  }) {
    final key = '${row['key']}';
    final valueJson = row['value_json'] as String?;
    final unreadable = _invalid(valueJson);
    final sensitivity = SettingsPolicy.classify(key);
    return {
      'key': key,
      'revision': ((row['revision'] as num?) ?? 0).toInt(),
      'updatedAt': row['updated_at'],
      if (!includeValue) 'redacted': true,
      if (includeValue && !unreadable)
        'value': SecretScrubber.scrub(_decode(valueJson)),
      if (includeValue && unreadable) 'unreadable': true,
      'writable': canWrite &&
          (sensitivity == SettingSensitivity.standard ||
              (sensitivity == SettingSensitivity.sensitive && admin)),
    };
  }

  return [
    ApiRoute(
      method: 'GET',
      path: '/api/v1/settings',
      permission: Permission.settingsRead,
      handler: (ctx) async {
        final admin = canAdmin(ctx);
        final canWrite = ctx.requireAuth.can(Permission.settingsWrite);
        final rows = await ReadSession.run(services.db,
            (session) => session.query('settings', orderBy: 'key ASC'));
        final items = <Map<String, Object?>>[];
        for (final row in rows) {
          final sensitivity = SettingsPolicy.classify('${row['key']}');
          if (sensitivity == SettingSensitivity.secret ||
              sensitivity == SettingSensitivity.internal) {
            continue;
          }
          final include = sensitivity == SettingSensitivity.standard || admin;
          items.add(entryJson(row,
              includeValue: include, admin: admin, canWrite: canWrite));
        }
        return ApiResult(200, {'items': items, 'total': items.length});
      },
    ),
    ApiRoute(
      method: 'GET',
      path: '/api/v1/settings/:key',
      permission: Permission.settingsRead,
      handler: (ctx) async {
        final key = (ctx.pathParams['key'] ?? '').trim();
        final sensitivity = SettingsPolicy.classify(key);
        if (sensitivity == SettingSensitivity.secret ||
            sensitivity == SettingSensitivity.internal) {
          throw ApiError.notFound('الإعداد غير موجود');
        }
        if (sensitivity == SettingSensitivity.sensitive && !canAdmin(ctx)) {
          throw ApiError.forbidden(
              'هذا الإعداد حساس ويتطلب صلاحية مالك السيرفر');
        }
        final row = await ReadSession.run(
            services.db,
            (session) async =>
                session.first('settings', where: 'key = ?', whereArgs: [key]));
        if (row == null) throw ApiError.notFound('الإعداد غير موجود');
        return ApiResult(
            200,
            entryJson(row,
                includeValue: true,
                admin: canAdmin(ctx),
                canWrite: ctx.requireAuth.can(Permission.settingsWrite)));
      },
    ),
    ApiRoute(
      method: 'PUT',
      path: '/api/v1/settings/:key',
      permission: Permission.settingsWrite,
      idempotent: true,
      handler: (ctx) async {
        final key = (ctx.pathParams['key'] ?? '').trim();
        final sensitivity = SettingsPolicy.classify(key);
        if (sensitivity == SettingSensitivity.secret ||
            sensitivity == SettingSensitivity.internal) {
          throw ApiError.notFound('الإعداد غير موجود');
        }
        if (sensitivity == SettingSensitivity.sensitive && !canAdmin(ctx)) {
          throw ApiError.forbidden(
              'هذا الإعداد حساس ويتطلب صلاحية مالك السيرفر');
        }
        final body = ctx.requireObjectBody();
        if (!body.containsKey('value')) {
          throw ApiError.badRequest('الحقل "value" مطلوب');
        }
        final value = body['value'];
        if (_containsSecretKey(value)) {
          throw ApiError.badRequest(
              'القيمة تحوي مفتاحاً سرّياً ولا تُخزَّن في الإعدادات');
        }
        final expected = body['expectedRevision'];
        if (expected is! int || expected < 0) {
          throw ApiError.badRequest(
              'الحقل "expectedRevision" مطلوب ويجب أن يكون رقماً غير سالب');
        }
        final auth = ctx.requireAuth;
        try {
          final revision = await UnitOfWork(services.db).runLocal((txn) async {
            final next = await SettingsWriteRepository(txn)
                .put(key, value, expectedRevision: expected);
            await AuditLog(txn.raw, clock: services.clock).append(
              action: 'settings.put',
              outcome: 'success',
              actor: auth.deviceId,
              resource: 'settings:$key',
              detail: {
                'key': key,
                'revision': next,
                'sensitivity': sensitivity.name,
              },
              requestId: ctx.requestId,
            );
            return next;
          });
          return ApiResult(200, {'key': key, 'revision': revision});
        } catch (error) {
          throw writeErrorToApi(error);
        }
      },
    ),
  ];
}

import 'dart:convert';

import '../../data/access/read_session.dart';
import '../../data/adapters/legacy_state_projector.dart';
import '../../data/finance/financial_revision.dart';
import '../api_server.dart';
import '../permissions.dart';
import 'domain_support.dart';
import 'settings_policy.dart';

/// بصمة كل ما تعرضه الواجهات: المالية + الإعدادات + دفتر المالك + المزامنة.
/// تتغير عند أي كتابة أو مزامنة بوابة، فتعرف الأجهزة متى تُحدّث عرضها.
Future<String> stateRevision(ReadSession session) async {
  final money = await FinancialRevision.ofSession(session);
  final settings = await session.rawQuery(
      'SELECT COUNT(*) AS n, COALESCE(MAX(updated_at), \'\') AS m, '
      'COALESCE(SUM(revision), 0) AS r FROM settings');
  final owner = await session.rawQuery(
      'SELECT COUNT(*) AS n, COALESCE(SUM(revision), 0) AS r, '
      'COALESCE(SUM(CASE WHEN voided IS NULL THEN 0 ELSE 1 END), 0) AS v '
      'FROM owner_entries');
  final portal = await session.rawQuery(
      'SELECT COUNT(*) AS n, COALESCE(MAX(synced_at), \'\') AS m '
      'FROM portal_subscriptions');
  final fingerprint =
      '$money|${settings.first.values.join(':')}|${owner.first.values.join(':')}'
      '|${portal.first.values.join(':')}';
  // بصمة قصيرة ثابتة بدل نص طويل.
  var hash = 0xcbf29ce484222325;
  for (final unit in utf8.encode(fingerprint)) {
    hash = ((hash ^ unit) * 0x100000001b3) & 0x7fffffffffffffff;
  }
  return hash.toRadixString(16);
}

/// لقطة الحالة كما تقرؤها شاشات التطبيق (نفس شكل الحالة القديمة)، للقراءة فقط.
/// الكتابة تتم حصراً عبر مسارات العمليات؛ هذه اللقطة لا تُكتب محلياً.
List<ApiRoute> stateRoutes(DomainServices services) => [
      ApiRoute(
        method: 'GET',
        path: '/api/v1/state/revision',
        permission: Permission.financeRead,
        handler: (ctx) => ReadSession.run(services.db, (session) async =>
            ApiResult(200, {'revision': await stateRevision(session)})),
      ),
      ApiRoute(
        method: 'GET',
        path: '/api/v1/state/snapshot',
        permission: Permission.financeRead,
        handler: (ctx) => ReadSession.run(services.db, (session) async {
          final revision = await stateRevision(session);
          if ((ctx.query['known'] ?? '') == revision) {
            return ApiResult(200, {'revision': revision, 'unchanged': true});
          }
          final state = await const LegacyStateProjector().project(session);
          final admin = ctx.requireAuth.can(Permission.serverAdmin);
          final settings = <String, Object?>{
            for (final entry
                in Map<String, Object?>.from(state['settings'] as Map).entries)
              if (SettingsPolicy.classify(entry.key) !=
                      SettingSensitivity.secret &&
                  (admin || !_ownerKey(entry.key)))
                entry.key: entry.value
          };
          final portal = await session.query('portal_subscriptions',
              orderBy: 'subscription_id ASC');
          final syncedAt = portal
              .map((row) => '${row['synced_at']}')
              .fold<String>('', (a, b) => a.compareTo(b) >= 0 ? a : b);
          return ApiResult(200, {
            'revision': revision,
            'state': {
              'customers': state['customers'],
              'transactions': state['transactions'],
              'closedPeriods': state['closedPeriods'],
              'settings': settings,
            },
            'subscriptions': [
              for (final row in portal) _decode('${row['raw_json']}')
            ].whereType<Map>().toList(),
            'portalSyncedAt': syncedAt.isEmpty ? null : syncedAt,
          });
        }),
      ),
    ];

bool _ownerKey(String key) =>
    key.startsWith('owner') || key == 'ownerLedger';

Object? _decode(String raw) {
  try {
    return jsonDecode(raw);
  } on FormatException {
    return null;
  }
}

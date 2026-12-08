@Tags(['integration'])
library;

import 'package:flutter_test/flutter_test.dart';
import 'package:wakeel_app/server/agent_identity.dart';
import 'package:wakeel_app/server/auth_service.dart';
import 'package:wakeel_app/server/portal_sync.dart';

import '../support/relational_env.dart';

/// كل اسم مستخدم حساب وكيل مختلف.
class _TwoAgents implements PortalAuthenticator {
  @override
  Future<AgentIdentity> authenticate({
    required String username,
    required String password,
  }) async =>
      AgentIdentity(portalAccountId: 'P-$username', agentName: username);
}

/// قارئ وهمي: لا شبكة ولا بيانات حقيقية.
class _Reader implements PortalReader {
  String? account = 'P-1';
  List<Map<String, dynamic>> rows = [];
  int? reportedTotal;
  String? accountAfterFetch;
  int calls = 0;

  @override
  Future<String?> accountId() async =>
      calls > 0 ? (accountAfterFetch ?? account) : account;

  @override
  Future<({int total, List<Map<String, dynamic>> items})> subscriptions(
      int page, int pageSize) async {
    calls++;
    return (
      total: reportedTotal ?? rows.length,
      items: rows.skip((page - 1) * pageSize).take(pageSize).toList(),
    );
  }
}

Map<String, dynamic> _item(String id, {String expires = '2026-02-01T00:00:00Z'}) =>
    {
      'self': {'id': id},
      'customer': {'id': 'c-$id', 'displayValue': 'مشترك $id'},
      'username': 'u$id',
      'status': 'Active',
      'expires': expires,
      'hasActiveSession': true,
      'bundle': {'displayValue': 'FIBER 35'},
      'password': 'must-not-be-stored',
    };

void main() {
  late RelationalEnv env;
  late _Reader reader;
  var now = DateTime.utc(2026, 1, 10, 12);

  PortalSync sync() => PortalSync(
      db: env.db, clock: () => now, reader: reader, pageSize: 2);

  Future<void> bind(String account) => env.db.insert('api_identity', {
        'id': 1,
        'portal_account_id': account,
        'agent_name': 'وكيل',
        'updated_at': now.toIso8601String(),
      });

  Future<int> stored() async =>
      (await env.db.query('portal_subscriptions')).length;

  setUp(() async {
    env = RelationalEnv();
    await env.setUp();
    reader = _Reader()..rows = [for (var i = 1; i <= 5; i++) _item('$i')];
    now = DateTime.utc(2026, 1, 10, 12);
  });

  tearDown(() => env.tearDown());

  test('دخولان متزامنان لحسابين على قاعدة جديدة: يُربط واحد ويُرفض الآخر',
      () async {
    final auth = AuthService(env.db, portal: _TwoAgents());
    Future<Object> attempt(String user) async {
      try {
        await auth.loginWithPortal(
            username: user,
            password: 'x',
            deviceName: user,
            platform: 'test');
        return user;
      } on ApiAuthException catch (error) {
        return error;
      }
    }

    final results = await Future.wait([attempt('a'), attempt('b')]);
    expect(results.whereType<String>(), hasLength(1));
    expect(results.whereType<ApiAuthException>().single.code, 'agent_mismatch');
    expect((await auth.savedIdentity())!.portalAccountId,
        'P-${results.whereType<String>().single}');
  });

  test('كل الصفحات تُكتب بحقول التطبيق وبلا أسرار، ثم تُحدَّث', () async {
    await bind('P-1');
    final service = sync();
    expect(await service.run(), PortalSyncResult.synced);
    expect(await stored(), 5);
    final row = (await env.db.query('portal_subscriptions',
            where: "subscription_id = '1'"))
        .single;
    expect(row['customer_id'], 'c-1');
    expect(row['plan_name'], 'FIBER 35');
    expect('${row['raw_json']}', isNot(contains('must-not-be-stored')));

    expect(await service.run(), PortalSyncResult.throttled);
    now = now.add(const Duration(minutes: 16));
    reader.rows[0] = _item('1', expires: '2026-03-01T00:00:00Z');
    expect(await service.run(), PortalSyncResult.synced);
    expect(
        (await env.db.query('portal_subscriptions',
                where: "subscription_id = '1'"))
            .single['expires_at'],
        '2026-03-01T00:00:00Z');
  });

  test('لا ربط أو لا جلسة أو حساب آخر: لا يُكتب شيء', () async {
    expect(await sync().run(), PortalSyncResult.notBound);
    await bind('P-1');
    reader.account = null;
    expect(await sync().run(), PortalSyncResult.noSession);
    reader.account = 'P-OTHER';
    expect(await sync().run(), PortalSyncResult.agentMismatch);
    expect(reader.calls, 0);
    expect(await stored(), 0);
  });

  test('تبدّل الحساب أثناء الجلب أو قائمة ناقصة: لا يُكتب شيء', () async {
    await bind('P-1');
    reader.accountAfterFetch = 'P-OTHER';
    expect(await sync().run(), PortalSyncResult.agentMismatch);
    reader
      ..accountAfterFetch = null
      ..calls = 0
      ..reportedTotal = 9;
    expect(await sync().run(), PortalSyncResult.incomplete);
    expect(await stored(), 0);
  });
}

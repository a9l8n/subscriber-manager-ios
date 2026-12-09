@Tags(['integration'])
library;

import 'dart:convert';
import 'dart:math';

import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:wakeel_app/server/agent_identity.dart';
import 'package:wakeel_app/server/api_server.dart';
import 'package:wakeel_app/server/permissions.dart';
import 'package:wakeel_app/services/central/admin_api.dart';
import 'package:wakeel_app/services/central/central_api_client.dart';
import 'package:wakeel_app/services/central/central_session.dart';
import 'package:wakeel_app/services/central/secure_session_store.dart';

import '../support/relational_env.dart';

class _Portal implements PortalAuthenticator {
  @override
  Future<AgentIdentity> authenticate({
    required String username,
    required String password,
  }) async =>
      const AgentIdentity(portalAccountId: 'P-1', agentName: 'وكيل اختبار');
}

/// جهازان مقترنان لمديري الوكالة: هوية وسر مستقلان لكل جهاز، والتدقيق يسمّي المنفّذ.
void main() {
  late RelationalEnv env;
  late MilanoApiServer server;
  late DateTime now;

  setUp(() async {
    env = RelationalEnv();
    await env.setUp();
    now = DateTime.utc(2026, 1, 1, 12);
    server = MilanoApiServer(
      db: env.db,
      portalAuthenticator: _Portal(),
      clock: () => now,
      random: Random(3),
      extraRoutes: [
        ApiRoute(
          method: 'POST',
          path: '/api/v1/test/write',
          permission: Permission.financeWrite,
          idempotent: true,
          handler: (ctx) async => const ApiResult(200, {'operationId': 'op-x'}),
        ),
      ],
    );
    await server.start();
  });

  tearDown(() async {
    await server.close();
    await env.tearDown();
  });

  ({CentralApiClient client, MemorySessionStore store, CentralSessionService session})
      device() {
    final store = MemorySessionStore();
    final client =
        CentralApiClient(
        config: CentralApiConfig([server.baseUri]), tokens: store);
    return (
      client: client,
      store: store,
      session: CentralSessionService(client: client, store: store),
    );
  }

  Future<CentralApiClient> ownerClient() async {
    final owner = device();
    await owner.session.login(
        username: 'agent', password: 'x', deviceName: 'حاسبة المكتب');
    return owner.client;
  }

  Future<String> pairingCode(CentralApiClient by, String role) async =>
      '${(await by.post('/api/v1/devices/pairing-code', body: {'role': role}))['code']}';

  Future<int> credentials() async =>
      (await env.db.query('api_device_credentials')).length;

  test('جهازان بصلاحيات كاملة وهويتين وسرّين مستقلين، بلا أسرار نصية', () async {
    final owner = await ownerClient();
    final one = device(), two = device();
    final a = await one.session.pair(
        code: await pairingCode(owner, 'partner'), deviceName: 'هاتف الأول');
    final b = await two.session.pair(
        code: await pairingCode(owner, 'partner'), deviceName: 'هاتف الثاني');

    expect(a.role, 'partner');
    expect(a.permissions, Permission.all);
    expect(b.permissions, Permission.all);
    expect(a.deviceId, isNot(b.deviceId));
    expect(a.token, isNot(b.token));
    expect(one.store.credential!.secret, isNot(two.store.credential!.secret));

    final stored = jsonEncode(await env.db.query('api_device_credentials')) +
        jsonEncode(await env.db.query('api_audit_log'));
    expect(stored, isNot(contains(one.store.credential!.secret)));
    expect(stored, isNot(contains(one.store.token!)));
  });

  test('كل كتابة تُنسب لجهازها باسمه في التدقيق', () async {
    final owner = await ownerClient();
    final one = device(), two = device();
    final a = await one.session.pair(
        code: await pairingCode(owner, 'partner'), deviceName: 'هاتف الأول');
    final b = await two.session.pair(
        code: await pairingCode(owner, 'partner'), deviceName: 'هاتف الثاني');
    await one.client.post('/api/v1/test/write', idempotencyKey: 'k1');
    await two.client.post('/api/v1/test/write', idempotencyKey: 'k2');

    final audit = await one.client.get('/api/v1/audit');
    final writes = [
      for (final e in audit['items'] as List)
        if ((e as Map)['resource'] == 'POST /api/v1/test/write') e
    ];
    expect({for (final e in writes) e['actor']: e['actorName']},
        {a.deviceId: 'هاتف الأول', b.deviceId: 'هاتف الثاني'});
  });

  test('انتهاء الجلسة يتجدد لنفس الهوية، والرمز القديم يسقط', () async {
    final owner = await ownerClient();
    final one = device();
    final first = await one.session.pair(
        code: await pairingCode(owner, 'partner'), deviceName: 'هاتف');
    now = now.add(const Duration(hours: 13));

    final renewed = await one.session.current();
    expect(renewed.deviceId, first.deviceId);
    expect(renewed.token, isNot(first.token));
    expect(renewed.permissions, Permission.all);

    final stale = CentralApiClient(
        config: CentralApiConfig([server.baseUri]),
        tokens: MemorySessionStore(first.token));
    await expectLater(stale.get('/api/v1/auth/session'),
        throwsA(isA<CentralApiException>()));
  });

  test('الإلغاء يوقف الجهاز وحده، ولا يتجدد بعده', () async {
    final owner = await ownerClient();
    final one = device(), two = device();
    final a = await one.session.pair(
        code: await pairingCode(owner, 'partner'), deviceName: 'الأول');
    await two.session.pair(
        code: await pairingCode(owner, 'partner'), deviceName: 'الثاني');

    // الشريك يملك إدارة الأجهزة: الثاني يلغي الأول (هاتف مفقود).
    await two.client.post('/api/v1/devices/${a.deviceId}/revoke',
        idempotencyKey: 'r1');

    await expectLater(
        one.session.renew(), throwsA(isA<CentralApiException>()));
    expect(one.store.credential, isNull);
    expect(one.store.token, isNull);
    expect((await two.session.current()).role, 'partner');
    expect(await credentials(), 1);
  });

  test('سر خاطئ أو مهمل أكثر من 30 يوماً يُرفض', () async {
    final owner = await ownerClient();
    final one = device();
    final a = await one.session.pair(
        code: await pairingCode(owner, 'partner'), deviceName: 'هاتف');
    final real = one.store.credential!;

    one.store.credential = (deviceId: a.deviceId, secret: '${real.secret}x');
    await expectLater(
        one.session.renew(), throwsA(isA<CentralApiException>()));

    one.store.credential = real;
    now = now.add(const Duration(days: 31));
    await expectLater(
        one.session.renew(), throwsA(isA<CentralApiException>()));
  });

  test('الخروج ينهي سر الجهاز؛ وكل جهاز مقترن (موظف أيضاً) له سرّه لتجديد صامت', () async {
    final owner = await ownerClient();
    final one = device(), clerk = device();
    await one.session.pair(
        code: await pairingCode(owner, 'partner'), deviceName: 'هاتف');
    await clerk.session.pair(
        code: await pairingCode(owner, 'employee'), deviceName: 'موظف');
    // الموظف يتجدد بصمت كالشريك (لا اقتران كل 12 ساعة)، وبدوره هو لا بدور الشريك
    expect(clerk.store.credential, isNotNull);
    expect(await credentials(), 2);
    expect((await clerk.session.renew())!.role, 'employee');

    await one.session.logout();
    expect(one.store.credential, isNull);
    expect(await credentials(), 1);
  });

  test('دخول البوابة لا يتبنّى هوية جهاز شريك', () async {
    final owner = await ownerClient();
    final one = device(), other = device();
    final a = await one.session.pair(
        code: await pairingCode(owner, 'partner'), deviceName: 'هاتف');

    final login = await other.session.login(
        username: 'agent',
        password: 'x',
        deviceName: 'متصفح آخر',
        deviceId: a.deviceId);
    expect(login.deviceId, isNot(a.deviceId));
  });

  test('التخزين المحمي: الهوية تبقى بعد إعادة تشغيل التطبيق، والإلغاء يقطعها',
      () async {
    FlutterSecureStorage.setMockInitialValues({});
    ({CentralApiClient client, CentralSessionService session}) launch() {
      const store = SecureCentralSessionStore();
      final client = CentralApiClient(
          config: CentralApiConfig([server.baseUri]), tokens: store);
      return (
        client: client,
        session: CentralSessionService(client: client, store: store),
      );
    }

    final owner = await ownerClient();
    final paired = await launch().session.pair(
        code: await pairingCode(owner, 'partner'), deviceName: 'هاتف محفوظ');

    now = now.add(const Duration(days: 2));
    final renewed = await launch().session.current();
    expect(renewed.deviceId, paired.deviceId);

    final admin = AdminApi(await ownerClient());
    final listed = await admin.devices();
    expect([for (final d in listed['items'] as List) (d as Map)['name']],
        contains('هاتف محفوظ'));
    await admin.revokeDevice(paired.deviceId, idempotencyKey: 'revoke-1');

    await expectLater(
        launch().session.current(), throwsA(isA<CentralApiException>()));
    const store = SecureCentralSessionStore();
    expect(await store.read(), isNull);
    expect(await store.readCredential(), isNull);
  });

  test('سر محفوظ تالف يُعامل كغياب', () async {
    FlutterSecureStorage.setMockInitialValues(
        {SecureCentralSessionStore.credentialKey: '{'});
    expect(await const SecureCentralSessionStore().readCredential(), isNull);
  });
}

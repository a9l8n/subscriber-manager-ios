// الوضع المركزي: جلسة الجهاز تتجدد بصمت (بلا مطالبة)، الصلاحيات من السيرفر،
// الانقطاع لا يفصل الجهاز، والرفض النهائي وحده يصل للواجهة. لا بيانات اعتماد بوابة على الجهاز.
@Tags(['integration'])
library;

import 'dart:io';
import 'dart:math';

import 'package:flutter_test/flutter_test.dart';
import 'package:wakeel_app/server/agent_identity.dart';
import 'package:wakeel_app/server/api_server.dart';
import 'package:wakeel_app/server/domain/domain_routes.dart';
import 'package:wakeel_app/services/central/central_api_client.dart';
import 'package:wakeel_app/services/central/central_repositories.dart';
import 'package:wakeel_app/services/central/central_session.dart';

import '../support/relational_env.dart';

class _Portal implements PortalAuthenticator {
  int calls = 0;
  @override
  Future<AgentIdentity> authenticate(
      {required String username, required String password}) async {
    calls++;
    return const AgentIdentity(
        portalAccountId: 'P-1', agentName: 'وكيل اصطناعي', partnerId: '1');
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  setUpAll(() => HttpOverrides.global = null);
  late RelationalEnv env;
  late MilanoApiServer server;
  late _Portal portal;

  setUp(() async {
    env = RelationalEnv();
    await env.setUp();
    portal = _Portal();
    server = MilanoApiServer(
      db: env.db,
      portalAuthenticator: portal,
      random: Random(5),
      extraRoutes: centralDomainRoutes(env.db),
    );
    await server.start();
  });
  tearDown(() async {
    await server.close();
    await env.tearDown();
  });

  CentralRepositories repos(MemorySessionStore store) => CentralRepositories(
      client: CentralApiClient(
          config: CentralApiConfig([server.baseUri]), tokens: store),
      store: store);

  /// مالك يدخل مرة واحدة (مرحلة التأسيس) ثم يقترن جهاز موظف برمز اقتران.
  Future<(CentralRepositories, MemorySessionStore)> pairedEmployee(
      String role) async {
    final ownerStore = MemorySessionStore();
    final owner = repos(ownerStore);
    await owner.session
        .login(username: 'agent', password: 'pw', deviceName: 'مكتب');
    final code = await owner.client.post('/api/v1/devices/pairing-code',
        body: {'role': role});
    final store = MemorySessionStore();
    final device = repos(store);
    await device.session
        .pair(code: '${code['code']}', deviceName: 'iPhone', platform: 'ios');
    return (device, store);
  }

  Future<void> expireAllSessions() => env.db.update('api_sessions',
      {'expires_at': '2000-01-01T00:00:00.000Z'});

  test('انتهاء جلسة الجهاز: تجديد صامت بلا دخول بوابة، حتى مع طلبات متزامنة',
      () async {
    final (device, store) = await pairedEmployee('employee');
    final portalCalls = portal.calls;
    final oldToken = store.token;
    await expireAllSessions();

    final results = await Future.wait([
      for (var i = 0; i < 5; i++) device.client.get('/api/v1/auth/session')
    ].map((f) => f.catchError((_) => <String, dynamic>{})));
    expect(results, hasLength(5));

    // طلب عادي (غير مصادقة) بعد الانتهاء: ينجح بالتجديد التلقائي
    await expireAllSessions();
    final before = device.client.renewAttempts;
    final reads = await Future.wait([
      for (var i = 0; i < 5; i++)
        device.client.get('/api/v1/subscribers', query: {'pageSize': '1'})
    ]);
    expect(reads, everyElement(isA<Map>()));
    expect(device.client.renewAttempts - before, 1,
        reason: 'تجديد واحد مشترك للطلبات المتزامنة');
    expect(store.token, isNot(oldToken), reason: 'رمز جديد محفوظ');
    expect(portal.calls, portalCalls,
        reason: 'لا اتصال بالبوابة ولا بيانات اعتمادها بالجهاز');
    expect(store.credential, isNotNull);
    // الدور يبقى من السيرفر بعد التجديد
    final info = await device.session.current();
    expect(info.role, 'employee');
  });

  test('صلاحيات الموظف تبقى مفروضة بعد التجديد: 403 لا مطالبة دخول', () async {
    final (device, _) = await pairedEmployee('employee');
    await expireAllSessions();
    await expectLater(
        device.client.post('/api/v1/devices/pairing-code',
            body: {'role': 'viewer'}),
        throwsA(isA<CentralApiException>()
            .having((e) => e.status, 'status', 403)));
  });

  test('المشاهد: القراءة تعمل والكتابة مرفوضة بعد التجديد', () async {
    final (device, _) = await pairedEmployee('viewer');
    await expireAllSessions();
    await device.client.get('/api/v1/subscribers', query: {'pageSize': '1'});
    await expectLater(
        device.client.post('/api/v1/devices/pairing-code',
            body: {'role': 'viewer'}),
        throwsA(isA<CentralApiException>().having((e) => e.status, 's', 403)));
  });

  test('انقطاع السيرفر أثناء التجديد: لا فصل ولا مسح للاقتران', () async {
    final (device, store) = await pairedEmployee('employee');
    await expireAllSessions();
    final credential = store.credential;
    await server.close();
    await expectLater(
        device.client.get('/api/v1/subscribers', query: {'pageSize': '1'}),
        throwsA(isA<CentralApiUnreachable>()));
    expect(store.credential, credential, reason: 'سرّ الجهاز باقٍ');
    expect(store.token, isNotNull);
    // السيرفر يعود: الجهاز يستأنف بلا اقتران جديد
    await server.start();
    final fresh = repos(store);
    await fresh.client.get('/api/v1/subscribers', query: {'pageSize': '1'});
  });

  test('رفض السيرفر النهائي لسرّ الجهاز (فُصل): 401 يصل للواجهة مرة واحدة',
      () async {
    final (device, store) = await pairedEmployee('employee');
    await expireAllSessions();
    store.credential =
        (deviceId: store.credential!.deviceId, secret: 'wrong-secret');
    final before = device.client.renewAttempts;
    await expectLater(
        device.client.get('/api/v1/subscribers', query: {'pageSize': '1'}),
        throwsA(isA<CentralApiException>().having((e) => e.status, 's', 401)));
    expect(device.client.renewAttempts - before, 1,
        reason: 'محاولة واحدة لا حلقة');
  });

  test('جهاز فصله المالك: لا يتجدد أبداً ويحتاج اقتراناً جديداً', () async {
    final ownerStore = MemorySessionStore();
    final owner = repos(ownerStore);
    await owner.session
        .login(username: 'agent', password: 'pw', deviceName: 'مكتب');
    final code = await owner.client
        .post('/api/v1/devices/pairing-code', body: {'role': 'employee'});
    final store = MemorySessionStore();
    final device = repos(store);
    final info = await device.session
        .pair(code: '${code['code']}', deviceName: 'Android', platform: 'android');
    await owner.client.post('/api/v1/devices/${info.deviceId}/revoke',
        idempotencyKey: 'revoke-1');
    await expireAllSessions();
    await expectLater(
        device.client.get('/api/v1/subscribers', query: {'pageSize': '1'}),
        throwsA(isA<CentralApiException>().having((e) => e.status, 's', 401)));
    expect(store.credential, isNull, reason: 'السرّ المرفوض يُمسح محلياً');
  });
}

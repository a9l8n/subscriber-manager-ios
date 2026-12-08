// دخولان متزامنان لحسابين: لا يحصل أحدهما على هوية الآخر.
// بوابة وهمية بالكامل: لا شبكة ولا بيانات حقيقية.
import 'dart:convert';

import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:wakeel_app/server/agent_identity.dart';
import 'package:wakeel_app/server/auth_service.dart';
import 'package:wakeel_app/server/ftth_portal_authenticator.dart';
import 'package:wakeel_app/services/ftth_api.dart';

import '../support/relational_env.dart';

/// جلسة تشبه `FtthApi`: رمز واحد متغيّر، و`currentUser` يتبع آخر دخول.
class _Session implements PortalSessionApi {
  String? _user;

  @override
  Future<void> login(String username, String password) async {
    _user = username;
    await Future<void>.delayed(const Duration(milliseconds: 30));
  }

  @override
  Future<Map<String, dynamic>> currentUser() async => {
        'self': {'id': 'P-$_user'},
        'name': 'وكيل $_user',
      };
}

AgentIdentity _resolve(Map<String, dynamic> model) => AgentIdentity(
    portalAccountId: '${(model['self'] as Map)['id']}',
    agentName: '${model['name']}');

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test('جلسة بوابة مشتركة: كل دخول متزامن يعود بهويته هو', () async {
    final authenticator = FtthApiPortalAuthenticator(
        session: _Session(), identityResolver: _resolve);

    final other = authenticator.authenticate(username: 'X', password: 'p');
    await Future<void>.delayed(const Duration(milliseconds: 5));
    final owner = authenticator.authenticate(username: 'A', password: 'p');

    expect((await other).portalAccountId, 'P-X');
    expect((await owner).portalAccountId, 'P-A');
  });

  test('جلسة لكل محاولة: متوازيتان وكلٌّ بهويته', () async {
    var created = 0;
    final authenticator = FtthApiPortalAuthenticator(
        newSession: () {
          created++;
          return _Session();
        },
        identityResolver: _resolve);

    final results = await Future.wait([
      for (final user in ['X', 'A', 'B'])
        authenticator.authenticate(username: user, password: 'p')
    ]);
    expect([for (final r in results) r.portalAccountId], ['P-X', 'P-A', 'P-B']);
    expect(created, 3);
  });

  test('FtthApi الحقيقي المعزول لا يحفظ بياناته ولا يستعير المحفوظة', () async {
    FlutterSecureStorage.setMockInitialValues(
        {'ftth_user': 'A', 'ftth_pass': 'saved'});
    final requested = <String>[];
    // الحساب X: رمزه يُرفض عند قراءة الهوية (انتهت جلسته).
    final client = MockClient((request) async {
      requested.add(request.url.path);
      if (request.url.path.endsWith('/token')) {
        requested.add('user=${request.bodyFields['username']}');
        return http.Response(
            jsonEncode({'access_token': 't', 'expires_in': 3600}), 200);
      }
      return http.Response('', 401);
    });
    final api = FtthApi(client: client, persistCredentials: false);
    await api.login('X', 'wrong-owner');
    await expectLater(api.currentUser(), throwsA(isA<FtthApiException>()));
    await api.logout();

    expect(requested.where((r) => r.startsWith('user=')), ['user=X']);
    const storage = FlutterSecureStorage();
    expect(await storage.read(key: 'ftth_user'), 'A');
    expect(await storage.read(key: 'ftth_pass'), 'saved');
  });

  group('على السيرفر', () {
    late RelationalEnv env;
    late List<String> adopted;
    late AuthService auth;

    setUp(() async {
      env = RelationalEnv();
      await env.setUp();
      adopted = [];
      auth = AuthService(env.db,
          portal: FtthApiPortalAuthenticator(
              newSession: _Session.new,
              identityResolver: _resolve,
              onAccepted: (user, password) async => adopted.add(user)));
    });

    tearDown(() => env.tearDown());

    Future<Object> login(String user) => auth
        .loginWithPortal(
            username: user,
            password: 'p',
            deviceName: user,
            platform: 'test')
        .then<Object>((s) => s, onError: (Object e) => e);

    test('بعد الربط: دخول حساب آخر بالتزامن مع المالك يُرفض ولا يُعتمد',
        () async {
      await login('A');
      adopted.clear();

      final results = await Future.wait([login('X'), login('A')]);
      expect((results[0] as ApiAuthException).code, 'agent_mismatch');
      expect(results[1], isA<IssuedSession>());
      expect(adopted, ['A']);
      expect((await env.db.query('api_devices')), hasLength(2));
    });

    test('قاعدة جديدة: دخولان متزامنان، رابح واحد فقط ويُسجَّل الرفض',
        () async {
      final results = await Future.wait([login('X'), login('A')]);
      final accepted = results.whereType<IssuedSession>().toList();
      expect(accepted, hasLength(1));
      final bound =
          (await env.db.query('api_identity')).single['portal_account_id'];
      expect(bound, accepted.single.auth.agent!.portalAccountId);
      expect(adopted, ['$bound'.substring(2)]);
      expect(
          await env.db.query('api_audit_log',
              where: "action = 'auth.login' AND outcome = 'denied'"),
          hasLength(1));
    });
  });
}

// حقل اسم الوكيل يحدده المالك؛ بلا تحديد يبقى الدخول مغلقاً. بيانات وهمية.
import 'package:flutter_test/flutter_test.dart';
import 'package:wakeel_app/server/agent_identity.dart';
import 'package:wakeel_app/server/ftth_portal_authenticator.dart';

class _Session implements PortalSessionApi {
  _Session(this.model);

  final Map<String, dynamic> model;

  @override
  Future<void> login(String username, String password) async {}

  @override
  Future<Map<String, dynamic>> currentUser() async => model;
}

void main() {
  final model = <String, dynamic>{
    'self': {'id': 'ACC-1', 'label': 'مكتب اختبار', 'n': 7},
  };

  Future<AgentIdentity> login(String? field, [Map<String, dynamic>? data]) =>
      FtthApiPortalAuthenticator(
        session: _Session(data ?? model),
        identityResolver: agentNameFromField(field),
      ).authenticate(username: 'u', password: 'p');

  test('بلا إعداد يبقى مغلقاً', () async {
    expect(agentNameFromField(null), isNull);
    expect(agentNameFromField('  '), isNull);
    await expectLater(login(null), throwsA(isA<PortalAuthException>()));
  });

  test('الحقل المعيّن يعطي الاسم، والمعرّف يبقى self.id', () async {
    final identity = await login('self.label');
    expect(identity.agentName, 'مكتب اختبار');
    expect(identity.portalAccountId, 'ACC-1');
  });

  test('حقل غائب أو غير نصي أو بلا معرّف يبقى مغلقاً', () async {
    for (final field in ['self.missing', 'self.n', 'self', 'a.b.c']) {
      await expectLater(login(field), throwsA(isA<PortalAuthException>()),
          reason: field);
    }
    await expectLater(login('name', {'name': 'x'}),
        throwsA(isA<PortalAuthException>()));
  });

  test('مسار غير صالح يوقف البدء', () {
    for (final bad in ['self..x', '.x', 'x y', "x['a']"]) {
      expect(() => agentNameFromField(bad), throwsFormatException,
          reason: bad);
    }
  });
}

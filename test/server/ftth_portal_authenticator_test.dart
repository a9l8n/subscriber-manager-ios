import 'package:flutter_test/flutter_test.dart';
import 'package:wakeel_app/server/agent_identity.dart';
import 'package:wakeel_app/server/ftth_portal_authenticator.dart';
import 'package:wakeel_app/services/ftth_api.dart';

class _FakeSession implements PortalSessionApi {
  Map<String, dynamic> model = {
    'self': {'id': 'P-77'},
    'partner': {'name': 'اسم غير معتمد'},
  };
  Object? loginError;
  Object? currentUserError;
  int loginCalls = 0;
  String? lastUser;
  String? lastPass;

  @override
  Future<void> login(String username, String password) async {
    loginCalls++;
    lastUser = username;
    lastPass = password;
    if (loginError != null) throw loginError!;
  }

  @override
  Future<Map<String, dynamic>> currentUser() async {
    if (currentUserError != null) throw currentUserError!;
    return model;
  }
}

void main() {
  group('موصّل بوابة FTTH', () {
    test('لا يعرض اسم وكيل مخترعاً بلا محلّل موثّق', () async {
      final session = _FakeSession();
      final authenticator = FtthApiPortalAuthenticator(session: session);
      await expectLater(
        authenticator.authenticate(username: 'agent', password: 'secret-pass'),
        throwsA(isA<PortalAuthException>()),
      );
      try {
        await authenticator.authenticate(
            username: 'agent', password: 'secret-pass');
      } on PortalAuthException catch (error) {
        expect(error.message, FtthApiPortalAuthenticator.identityBlockedMessage);
        expect(error.message, isNot(contains('secret-pass')));
      }
      expect(session.loginCalls, 2);
    });

    test('بمحلّل موثّق: يعيد الهوية ويستخدم self.id كمعرّف', () async {
      final session = _FakeSession();
      Map<String, dynamic>? seen;
      final authenticator = FtthApiPortalAuthenticator(
        session: session,
        identityResolver: (model) {
          seen = model;
          return const AgentIdentity(
              portalAccountId: 'ignored', agentName: 'وكيل حقيقي');
        },
      );
      final identity = await authenticator.authenticate(
          username: ' agent ', password: 'pw');
      expect(identity.portalAccountId, 'P-77');
      expect(identity.agentName, 'وكيل حقيقي');
      expect(identity.partnerId, 'P-77');
      expect(session.lastUser, 'agent');
      expect(identical(seen, session.model), isTrue);
    });

    test('محلّل يعيد اسماً فارغاً = رفض لا اسم افتراضي', () async {
      final authenticator = FtthApiPortalAuthenticator(
        session: _FakeSession(),
        identityResolver: (_) => const AgentIdentity(
            portalAccountId: 'P-77', agentName: '   '),
      );
      await expectLater(
        authenticator.authenticate(username: 'a', password: 'b'),
        throwsA(isA<PortalAuthException>()),
      );
    });

    test('غياب self.id = رفض', () async {
      final session = _FakeSession()..model = {'self': {}};
      final authenticator = FtthApiPortalAuthenticator(
        session: session,
        identityResolver: (_) => const AgentIdentity(
            portalAccountId: 'P-77', agentName: 'اسم'),
      );
      await expectLater(
        authenticator.authenticate(username: 'a', password: 'b'),
        throwsA(isA<PortalAuthException>()),
      );
    });

    test('رفض البوابة يعطي رسالة عربية بلا كلمة المرور', () async {
      final session = _FakeSession()
        ..loginError = FtthApiException('unauthorized', 401);
      final authenticator = FtthApiPortalAuthenticator(session: session);
      try {
        await authenticator.authenticate(
            username: 'agent', password: 'top-secret');
        fail('يجب أن يرفض');
      } on PortalAuthException catch (error) {
        expect(error.message, 'اسم المستخدم أو كلمة المرور غير صحيحة.');
        expect(error.message, isNot(contains('top-secret')));
        expect(error.retryable, isFalse);
      }
    });

    test('حد المحاولات يعطي رسالة انتظار', () async {
      final session = _FakeSession()
        ..loginError = FtthApiException('too many', 429);
      final authenticator = FtthApiPortalAuthenticator(session: session);
      try {
        await authenticator.authenticate(username: 'a', password: 'b');
        fail('يجب أن يرفض');
      } on PortalAuthException catch (error) {
        expect(error.message, contains('محاولات كثيرة'));
      }
    });

    test('فشل جلب بيانات الحساب = رفض واضح', () async {
      final session = _FakeSession()..currentUserError = StateError('boom');
      final authenticator = FtthApiPortalAuthenticator(
        session: session,
        identityResolver: (_) => const AgentIdentity(
            portalAccountId: 'x', agentName: 'y'),
      );
      await expectLater(
        authenticator.authenticate(username: 'a', password: 'b'),
        throwsA(isA<PortalAuthException>()),
      );
    });
  });
}

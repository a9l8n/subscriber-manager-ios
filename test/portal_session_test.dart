// مدير جلسة بوابة FTTH الموحّد: تجديد واحد مشترك، انتهاء وتجديد، انقطاع إنترنت بلا
// خروج، رفض بيانات الدخول بلا إغراق للبوابة، إعادة التشغيل، تغيير الحساب، السيرفر المركزي.
// بوابة وهمية بالكامل: لا شبكة ولا بيانات حقيقية.
import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:wakeel_app/screens/link_panel_screen.dart';
import 'package:wakeel_app/services/app_state.dart';
import 'package:wakeel_app/services/ftth_api.dart';

class _Portal {
  int tokenCalls = 0;
  int dataCalls = 0;
  bool networkUp = true;
  int tokenStatus = 200; // حالة نقطة الدخول
  String validPassword = 'pw1';
  int expiresIn = 3600;
  int _seq = 0;
  final revoked = <String>{}; // رموز ترفضها البوابة بـ401
  Duration tokenDelay = const Duration(milliseconds: 20);

  MockClient get client => MockClient((request) async {
        if (!networkUp) throw const SocketException('offline');
        if (request.url.path.endsWith('/token')) {
          tokenCalls++;
          await Future<void>.delayed(tokenDelay);
          if (tokenStatus != 200) return http.Response('{}', tokenStatus);
          if (request.bodyFields['password'] != validPassword) {
            return http.Response('{}', 400);
          }
          return http.Response(
              jsonEncode({'access_token': 't${++_seq}', 'expires_in': expiresIn}),
              200);
        }
        dataCalls++;
        final auth = request.headers['Authorization'] ?? '';
        if (revoked.contains(auth.replaceFirst('Bearer ', ''))) {
          return http.Response('{}', 401);
        }
        return http.Response(
            jsonEncode({'model': {'self': {'id': 'P1'}}}), 200);
      });
}

FtthApi _api(_Portal p) =>
    FtthApi(client: p.client, reloginBackoff: (_) => Duration.zero);

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  setUp(() => FlutterSecureStorage.setMockInitialValues({}));
  const storage = FlutterSecureStorage();

  test('دخول واحد ثم جلسة صالحة: لا تجديد ولا نافذة', () async {
    final p = _Portal();
    final api = _api(p);
    await api.login('agent', 'pw1');
    expect(api.sessionState.value, PortalSessionState.active);
    for (var i = 0; i < 5; i++) {
      await api.currentUser();
    }
    expect(p.tokenCalls, 1, reason: 'دخول وحيد فقط');
  });

  test('انتهاء الجلسة: تجديد تلقائي واحد حتى مع 6 طلبات متزامنة', () async {
    final p = _Portal()..expiresIn = 59; // منتهية فعلياً (مع هامش الـ60 ثانية)
    final api = _api(p);
    await api.login('agent', 'pw1');
    expect(p.tokenCalls, 1);
    p.expiresIn = 3600;
    await Future.wait([for (var i = 0; i < 6; i++) api.currentUser()]);
    expect(p.tokenCalls, 2, reason: 'تجديد واحد مشترك لا ستة');
    expect(api.sessionState.value, PortalSessionState.active);
  });

  test('401 متزامن من رمز مُلغى: تجديد واحد فقط وكل الطلبات تنجح', () async {
    final p = _Portal();
    final api = _api(p);
    await api.login('agent', 'pw1');
    p.revoked.add('t1'); // البوابة أبطلت الرمز من جهتها
    final results =
        await Future.wait([for (var i = 0; i < 5; i++) api.currentUser()]);
    expect(results, everyElement(isA<Map>()));
    expect(p.tokenCalls, 2, reason: 'تجديد واحد، والمتأخرون يستعملون الرمز الجديد');
  });

  test('انقطاع الإنترنت: لا خروج ولا حذف، ويعود تلقائياً عند رجوعه', () async {
    final p = _Portal()..expiresIn = 59;
    final api = _api(p);
    await api.login('agent', 'pw1');
    p.expiresIn = 3600;
    p.networkUp = false;
    await expectLater(api.currentUser(), throwsA(isA<SocketException>()));
    expect(api.sessionState.value, PortalSessionState.offline);
    expect(await api.savedUser(), 'agent', reason: 'الحساب يبقى مربوطاً');
    expect(await storage.read(key: 'ftth_pass'), 'pw1');
    // أثناء الانقطاع لا يُطلب من المستخدم شيء، ورجوع الشبكة يجدد وحده
    p.networkUp = true;
    await api.currentUser();
    expect(api.sessionState.value, PortalSessionState.active);
    expect(await api.restoreSession(), isTrue);
  });

  test('مهلة تصاعدية بعد فشل الشبكة: لا إغراق للبوابة', () async {
    final p = _Portal()..expiresIn = 59;
    final api = FtthApi(
        client: p.client, reloginBackoff: (_) => const Duration(seconds: 30));
    await api.login('agent', 'pw1');
    p.networkUp = false;
    await expectLater(api.currentUser(), throwsA(anything));
    p.networkUp = true;
    final before = p.tokenCalls;
    for (var i = 0; i < 3; i++) {
      await expectLater(api.currentUser(), throwsA(anything));
    }
    expect(p.tokenCalls, before, reason: 'ضمن المهلة لا طلب دخول جديد');
  });

  test('رفض البوابة بيانات الدخول: needsReauth بلا محاولات تلقائية، ثم مصادقة صريحة',
      () async {
    final p = _Portal()..expiresIn = 59;
    final api = _api(p);
    await api.login('agent', 'pw1');
    p.validPassword = 'changed'; // غُيّرت كلمة المرور على البوابة
    p.expiresIn = 3600;
    await expectLater(
        api.currentUser(),
        throwsA(isA<FtthApiException>().having((e) => e.status, 'status', 400)));
    expect(api.sessionState.value, PortalSessionState.needsReauth);
    final calls = p.tokenCalls;
    for (var i = 0; i < 4; i++) {
      await expectLater(api.currentUser(), throwsA(isA<FtthApiException>()));
    }
    expect(p.tokenCalls, calls, reason: 'لا تكرار محاولات بكلمة مرور مرفوضة');
    expect(await api.restoreSession(), isFalse);
    // مصادقة جديدة صريحة تعيد كل شيء
    await api.login('agent', 'changed');
    expect(api.sessionState.value, PortalSessionState.active);
    await api.currentUser();
  });

  test('خطأ مؤقت 503 من البوابة ليس رفضاً للحساب', () async {
    final p = _Portal()..expiresIn = 59;
    final api = _api(p);
    await api.login('agent', 'pw1');
    p.tokenStatus = 503;
    await expectLater(api.currentUser(), throwsA(isA<FtthApiException>()));
    expect(api.sessionState.value, PortalSessionState.offline);
    p.tokenStatus = 200;
    p.expiresIn = 3600;
    await api.currentUser();
    expect(api.sessionState.value, PortalSessionState.active);
  });

  test('إعادة التشغيل: الرمز الصالح يُستعاد بلا دخول جديد، المنتهي يُجدَّد مرة',
      () async {
    final p = _Portal();
    await (_api(p)).login('agent', 'pw1');
    expect(p.tokenCalls, 1);

    // «إغلاق التطبيق وفتحه»: نسخة جديدة على نفس التخزين الآمن
    final reopened = _api(p);
    expect(await reopened.restoreSession(), isTrue);
    expect(p.tokenCalls, 1, reason: 'لا طلب دخول: الرمز لم ينتهِ');
    expect(reopened.sessionState.value, PortalSessionState.active);
    await reopened.currentUser();
    expect(p.tokenCalls, 1);

    // رمز محفوظ منتهٍ
    await storage.write(
        key: 'ftth_token_exp',
        value: DateTime.now().subtract(const Duration(minutes: 5)).toUtc().toIso8601String());
    final later = _api(p);
    expect(await later.restoreSession(), isTrue);
    expect(p.tokenCalls, 2);
  });

  test('إعادة التشغيل بلا إنترنت: يبقى مربوطاً ويعمل بعد رجوعه', () async {
    final p = _Portal();
    await _api(p).login('agent', 'pw1');
    await storage.write(
        key: 'ftth_token_exp',
        value: DateTime.now().subtract(const Duration(minutes: 5)).toUtc().toIso8601String());
    p.networkUp = false;
    final reopened = _api(p);
    expect(await reopened.restoreSession(), isTrue,
        reason: 'الانقطاع المؤقت ليس سبب خروج');
    expect(reopened.sessionState.value, PortalSessionState.offline);
    expect(await reopened.savedUser(), 'agent');
    p.networkUp = true;
    await reopened.currentUser();
    expect(reopened.sessionState.value, PortalSessionState.active);
  });

  test('تسجيل الخروج الصريح يمسح كل شيء بما فيه الرمز', () async {
    final p = _Portal();
    final api = _api(p);
    await api.login('agent', 'pw1');
    expect(await storage.read(key: 'ftth_token'), isNotNull);
    await api.logout();
    expect(await api.savedUser(), isNull);
    expect(await storage.read(key: 'ftth_token'), isNull);
    expect(await storage.read(key: 'ftth_pass'), isNull);
    expect(api.sessionState.value, PortalSessionState.unlinked);
    expect(await _api(p).restoreSession(), isFalse);
  });

  test('تغيير الحساب: الرمز القديم لا يبقى والجلسة للحساب الجديد', () async {
    final p = _Portal();
    final api = _api(p);
    await api.login('agent', 'pw1');
    await api.logout();
    await api.login('other', 'pw1');
    expect(await api.savedUser(), 'other');
    await api.currentUser();
    expect(p.tokenCalls, 2);
  });

  test('الوضع المركزي: الجهاز لا يدخل البوابة ولا يمس بيانات اعتمادها', () async {
    FlutterSecureStorage.setMockInitialValues(
        {'ftth_user': 'leftover', 'ftth_pass': 'x'});
    final p = _Portal();
    final api = _api(p)..isServerManaged = () => true;
    await expectLater(api.login('a', 'b'),
        throwsA(isA<FtthApiException>().having((e) => e.status, 's', 403)));
    await expectLater(api.currentUser(), throwsA(isA<FtthApiException>()));
    expect(await api.restoreSession(), isFalse);
    expect(p.tokenCalls, 0);
    expect(p.dataCalls, 0);
  });

  group('واجهة الدخول الواحدة', () {
    Future<void> pump(WidgetTester tester) async {
      await tester.pumpWidget(const MaterialApp(
          home: Directionality(
              textDirection: TextDirection.rtl, child: LinkPanelScreen())));
      await tester.pump();
      await tester.pump();
    }

    tearDown(() {
      AppState.centralAdopted = false;
      AppState.i.api.sessionState.value = PortalSessionState.unknown;
    });

    testWidgets('الوضع المركزي: لا حقول دخول ولا كلمة مرور', (tester) async {
      AppState.centralAdopted = true;
      await pump(tester);
      expect(find.byType(TextField), findsNothing);
      expect(find.text('جلسة البوابة يديرها السيرفر المركزي'), findsOneWidget);
      expect(tester.takeException(), isNull);
    });

    testWidgets('وضع مستقل وجلسة منتهية: النموذج يظهر هنا فقط باسم الحساب جاهزاً',
        (tester) async {
      AppState.centralAdopted = false;
      FlutterSecureStorage.setMockInitialValues(
          {'ftth_user': 'agent', 'ftth_pass': 'old'});
      AppState.i.api.sessionState.value = PortalSessionState.needsReauth;
      await pump(tester);
      expect(find.byType(TextField), findsNWidgets(2));
      expect(find.text('agent'), findsOneWidget);
      expect(tester.takeException(), isNull);
    });

    testWidgets('وضع مستقل وجلسة سليمة: عرض الحالة بلا نموذج دخول', (tester) async {
      FlutterSecureStorage.setMockInitialValues(
          {'ftth_user': 'agent', 'ftth_pass': 'p'});
      AppState.i.api.sessionState.value = PortalSessionState.offline;
      await pump(tester);
      expect(find.byType(TextField), findsNothing);
      expect(find.textContaining('انقطاع مؤقت'), findsOneWidget);
      expect(tester.takeException(), isNull);
    });
  });
}

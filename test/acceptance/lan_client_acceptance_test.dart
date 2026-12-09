// قبول ميداني للعميل عبر الشبكة (يعمل بـ MILANO_ACCEPT_URL فقط): نفس كود الاتصال
// المستعمل في Windows/Android/iOS ضد سيرفر TLS حقيقي على شبكة المكتب.
@Tags(['acceptance'])
library;

import 'dart:io';

import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:wakeel_app/server/tls.dart';
import 'package:wakeel_app/services/central/admin_api.dart';
import 'package:wakeel_app/services/central/central_api_client.dart';
import 'package:wakeel_app/services/central/central_bootstrap.dart';
import 'package:wakeel_app/services/central/central_session.dart';
import 'package:wakeel_app/services/central/secure_session_store.dart';
import 'package:wakeel_app/services/central/server_identity.dart';
import 'package:wakeel_app/services/central/subscribers_api.dart';

void main() {
  final urlText = Platform.environment['MILANO_ACCEPT_URL'];
  final expectedFp = Platform.environment['MILANO_ACCEPT_FINGERPRINT'];
  final skip = urlText == null ? 'يتطلب MILANO_ACCEPT_URL' : false;

  test('اقتران وصلاحيات وإلغاء عبر TLS مثبّت على الشبكة', () async {
    HttpOverrides.global = null;
    SharedPreferences.setMockInitialValues({});
    FlutterSecureStorage.setMockInitialValues({});
    final url = Uri.parse(urlText!);
    final owner = CentralBootstrap.forTest(const SecureCentralSessionStore());

    // 1) بلا تثبيت: مرفوض ولا يُرسل شيء.
    final raw = await owner.buildForTest([url]);
    await expectLater(raw.client.get('/api/v1/health'),
        throwsA(isA<CentralApiIdentityException>()));

    // 2) بصمة السيرفر تطابق المعلنة على جهاز المكتب.
    final pending = await owner.pendingTrust([url]);
    expect(pending, isNotNull);
    expect(pending!.$2.fingerprint, expectedFp);
    await owner.trustServer(pending.$1, pending.$2);

    // 3) كلمة مرور بوابة خاطئة: لا جلسة.
    await expectLater(
        owner.connect([url],
            username: 'agent1', password: 'wrong', deviceName: 'مالك-ويندوز'),
        throwsA(isA<CentralApiException>()));

    // 4) دخول الوكيل (بوابة FTTH) ينشئ الجلسة بصلاحيات المالك.
    final info = await owner.connect([url],
        username: 'agent1',
        password: 'pw-agent',
        deviceName: 'مالك-ويندوز',
        platform: 'windows');
    expect(info.role, 'owner');
    expect(info.can('server.admin'), isTrue);
    final ownerClient = owner.repos!.client;
    final subs = await SubscribersApi(ownerClient).page();
    expect((subs['items'] as List).length, greaterThanOrEqualTo(3));

    // 5) اقتران جهاز بموظف (employee) برمز لمرة واحدة، مع تثبيت الشهادة نفسه.
    final code = (await AdminApi(ownerClient).pairingCode(role: 'employee'))['code'] as String;
    final probe = pending.$2;
    CentralApiClient clientFor(MemorySessionStore st) => CentralApiClient(
        config: CentralApiConfig([url]),
        tokens: st,
        verifyCertificate: CertificatePinSet([probe.der]).allows);
    final store = MemorySessionStore();
    final staffClient = clientFor(store);
    final staff = await CentralSessionService(client: staffClient, store: store)
        .pair(code: code, deviceName: 'موظف-أندرويد', platform: 'android');
    expect(staff.role, 'employee');
    expect(staff.can('server.admin'), isFalse);
    expect(((await SubscribersApi(staffClient).page())['items'] as List), isNotEmpty);

    // الرمز لمرة واحدة.
    final store2 = MemorySessionStore();
    await expectLater(
        CentralSessionService(client: clientFor(store2), store: store2)
            .pair(code: code, deviceName: 'مكرر', platform: 'ios'),
        throwsA(isA<CentralApiException>()));

    // 6) صلاحيات الموظف: لا إدارة أجهزة ولا نسخ احتياطي ولا رموز اقتران.
    for (final call in [
      () => AdminApi(staffClient).devices(),
      () => AdminApi(staffClient).backups(),
      () => AdminApi(staffClient).pairingCode(role: 'partner'),
    ]) {
      await expectLater(
          call(),
          throwsA(isA<CentralApiException>()
              .having((e) => e.status, 'status', 403)));
    }

    // 6b) الشريك (partner) = صلاحيات المالك الكاملة حسب نظام الأدوار المعتمد.
    final pcode = (await AdminApi(ownerClient).pairingCode(role: 'partner'))['code'] as String;
    final pstore = MemorySessionStore();
    final pclient = clientFor(pstore);
    final partner = await CentralSessionService(client: pclient, store: pstore)
        .pair(code: pcode, deviceName: 'شريك-ios', platform: 'ios');
    expect(partner.role, 'partner');
    expect(partner.can('server.admin'), isTrue);

    // 7) إلغاء جهاز الموظف من المالك يقطع جلسته فوراً.
    final devices = ((await AdminApi(ownerClient).devices())['items'] as List)
        .cast<Map>();
    final staffDevice = devices.firstWhere((d) => d['name'] == 'موظف-أندرويد');
    await AdminApi(ownerClient)
        .revokeDevice('${staffDevice['deviceId']}', idempotencyKey: 'revoke-accept-1');
    await expectLater(
        SubscribersApi(staffClient).page(),
        throwsA(isA<CentralApiException>()
            .having((e) => e.status, 'status', 401)));
  }, skip: skip, timeout: const Timeout(Duration(minutes: 3)));

  // الخدمة المثبّتة فعلاً (بوابة FTTH حقيقية: لا دخول هنا): الهوية والاتصال فقط.
  test('الخدمة المثبّتة: بصمة TLS مطابقة والصحة عبر HTTPS مثبّت', () async {
    HttpOverrides.global = null;
    SharedPreferences.setMockInitialValues({});
    FlutterSecureStorage.setMockInitialValues({});
    final probeUrl = Platform.environment['MILANO_PROBE_URL'];
    final probeFp = Platform.environment['MILANO_PROBE_FP'];
    final url = Uri.parse(probeUrl!);
    final boot = CentralBootstrap.forTest(const SecureCentralSessionStore());
    final raw = await boot.buildForTest([url]);
    await expectLater(raw.client.get('/api/v1/health'),
        throwsA(isA<CentralApiIdentityException>()));
    final pending = await boot.pendingTrust([url]);
    expect(pending!.$2.fingerprint, probeFp);
    await boot.trustServer(pending.$1, pending.$2);
    final health = await (await boot.buildForTest([url])).client.get('/api/v1/health');
    expect((health['data'] as Map?)?['status'] ?? health['status'], 'ok');
    // بلا رمز لا بيانات: مسار محمي يرفض.
    await expectLater(
        SubscribersApi((await boot.buildForTest([url])).client).page(),
        throwsA(isA<CentralApiException>().having((e) => e.status, 'status', 401)));
  }, skip: Platform.environment['MILANO_PROBE_URL'] == null ? 'يتطلب MILANO_PROBE_URL' : false);
}

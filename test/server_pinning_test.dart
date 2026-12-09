import 'dart:convert';
import 'dart:io';

import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:wakeel_app/server/tls.dart';
import 'package:wakeel_app/services/central/central_api_client.dart';
import 'package:wakeel_app/services/central/central_bootstrap.dart';
import 'package:wakeel_app/services/central/secure_session_store.dart';
import 'package:wakeel_app/services/central/server_identity.dart';

String? _openssl() {
  for (final c in [
    'openssl',
    r'C:\Program Files\Git\usr\bin\openssl.exe',
    '/usr/bin/openssl',
  ]) {
    try {
      if (Process.runSync(c, ['version']).exitCode == 0) return c;
    } catch (_) {}
  }
  return null;
}

Future<HttpServer> _serve(Directory dir, String name, String openssl) async {
  final cert = '${dir.path}/$name-cert.pem', key = '${dir.path}/$name-key.pem';
  final r = await Process.run(openssl, [
    'req', '-x509', '-newkey', 'rsa:2048', '-nodes', '-keyout', key, //
    '-out', cert, '-days', '1', '-subj', '/CN=127.0.0.1',
    '-addext', 'subjectAltName=IP:127.0.0.1',
  ]);
  expect(r.exitCode, 0);
  final tls = await ServerTlsConfig.fromPemFiles(
      certificatePath: cert, privateKeyPath: key);
  final server = await HttpServer.bindSecure(
      InternetAddress.loopbackIPv4, 0, tls.context);
  server.listen((req) async {
    req.response
      ..headers.contentType = ContentType.json
      ..write(jsonEncode({'ok': true}));
    await req.response.close();
  });
  return server;
}

void main() {
  final openssl = _openssl();
  final skip = openssl == null ? 'openssl غير متاح' : false;

  late Directory dir;
  late HttpServer a, b;
  late CentralBootstrap boot;
  late Uri urlA, urlB;

  setUpAll(() async {
    if (openssl == null) return;
    dir = await Directory.systemTemp.createTemp('milano_pin_test_');
    a = await _serve(dir, 'a', openssl);
    b = await _serve(dir, 'b', openssl);
    urlA = Uri.parse('https://127.0.0.1:${a.port}');
    urlB = Uri.parse('https://127.0.0.1:${b.port}');
  });

  setUp(() {
    SharedPreferences.setMockInitialValues({});
    FlutterSecureStorage.setMockInitialValues({});
    boot = CentralBootstrap.forTest(const SecureCentralSessionStore());
  });

  tearDownAll(() async {
    if (openssl == null) return;
    await a.close(force: true);
    await b.close(force: true);
    await dir.delete(recursive: true);
  });

  test('البصمة المقروءة تطابق بصمة openssl للشهادة نفسها', () async {
    final probe = await probeServerCertificate(urlA);
    final out = await Process.run(openssl!, [
      'x509', '-in', '${dir.path}/a-cert.pem', '-noout', '-fingerprint', //
      '-sha256'
    ]);
    final expected = '${out.stdout}'.trim().split('=').last;
    expect(probe.fingerprint, expected);
  }, skip: skip);

  test('غير مثبّت: يُطلب التأكيد ثم يُقبل بعد التثبيت فقط', () async {
    final pending = await boot.pendingTrust([urlA]);
    expect(pending, isNotNull);
    await boot.trustServer(pending!.$1, pending.$2);
    expect(await boot.pendingTrust([urlA]), isNull);
    final repos = await boot.buildForTest([urlA]);
    expect(await repos.client.get('/api/v1/health'), isA<Map>());
  }, skip: skip);

  test('شهادة ذاتية بلا تثبيت تُرفض ولا يُرسل شيء', () async {
    final repos = await boot.buildForTest([urlA]);
    await expectLater(repos.client.get('/api/v1/health'),
        throwsA(isA<CentralApiIdentityException>()));
  }, skip: skip);

  test('شهادة مختلفة عن المثبّتة (انتحال السيرفر) تُرفض', () async {
    final probeA = await probeServerCertificate(urlA);
    // المثبّت لعنوان B هو شهادة A: B يعرض شهادة مختلفة.
    await boot.trustServer(urlB, probeA);
    final repos = await boot.buildForTest([urlB]);
    await expectLater(repos.client.get('/api/v1/health'),
        throwsA(isA<CentralApiIdentityException>()));
  }, skip: skip);

  test('التثبيت لا يعمل لعناوين http', () async {
    await expectLater(probeServerCertificate(Uri.parse('http://127.0.0.1:1')),
        throwsA(isA<CentralApiConfigException>()));
    expect(await boot.pendingTrust([Uri.parse('http://127.0.0.1:1')]), isNull);
  });
}

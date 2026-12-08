@Tags(['integration'])
library;

import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:wakeel_app/server/agent_identity.dart';
import 'package:wakeel_app/server/api_server.dart';
import 'package:wakeel_app/server/tls.dart';
import 'package:wakeel_app/services/central/central_api_client.dart';

import '../support/relational_env.dart';

class _FakePortal implements PortalAuthenticator {
  @override
  Future<AgentIdentity> authenticate({
    required String username,
    required String password,
  }) async =>
      const AgentIdentity(
          portalAccountId: 'P-100', agentName: 'وكيل اختبار', partnerId: '1');
}

String? _opensslPath() {
  for (final candidate in [
    'openssl',
    r'C:\Program Files\Git\usr\bin\openssl.exe',
    '/usr/bin/openssl',
    '/usr/local/bin/openssl',
  ]) {
    try {
      final result = Process.runSync(candidate, ['version']);
      if (result.exitCode == 0) return candidate;
    } catch (_) {}
  }
  return null;
}

void main() {
  final openssl = _opensslPath();
  final skip = openssl == null ? 'openssl غير متاح لتوليد شهادة اختبار' : false;

  late RelationalEnv env;
  late MilanoApiServer server;
  late ServerTlsConfig tls;
  late CertificatePinSet pins;
  late Directory certDir;

  setUpAll(() async {
    if (openssl == null) return;
    certDir = await Directory.systemTemp.createTemp('milano_tls_test_');
    final certPath = '${certDir.path}${Platform.pathSeparator}cert.pem';
    final keyPath = '${certDir.path}${Platform.pathSeparator}key.pem';
    final result = await Process.run(openssl, [
      'req',
      '-x509',
      '-newkey',
      'rsa:2048',
      '-nodes',
      '-keyout',
      keyPath,
      '-out',
      certPath,
      '-days',
      '1',
      '-subj',
      '/CN=127.0.0.1',
      '-addext',
      'subjectAltName=IP:127.0.0.1',
    ]);
    expect(result.exitCode, 0,
        reason: '${result.stderr}'.trim().isEmpty ? null : '${result.stderr}');
    tls = await ServerTlsConfig.fromPemFiles(
        certificatePath: certPath, privateKeyPath: keyPath);
    pins = CertificatePinSet.fromPem([await File(certPath).readAsString()]);
  });

  setUp(() async {
    if (openssl == null) return;
    env = RelationalEnv();
    await env.setUp();
    server = MilanoApiServer(
      db: env.db,
      portalAuthenticator: _FakePortal(),
      securityContext: tls.context,
      port: 0,
    );
    await server.start();
  });

  tearDown(() async {
    if (openssl == null) return;
    await server.close();
    await env.tearDown();
  });

  tearDownAll(() async {
    if (openssl == null) return;
    try {
      await certDir.delete(recursive: true);
    } catch (_) {}
  });

  test('HTTPS بتثبيت الشهادة ينجح، وبلا تثبيت أو بتثبيت خاطئ يُرفض', () async {
    expect(server.isSecure, isTrue);
    expect(server.baseUri.scheme, 'https');
    final uri = server.baseUri.resolve('/api/v1/health');

    final pinned = HttpClient()
      ..badCertificateCallback = (cert, host, port) => pins.allows(cert);
    try {
      final response = await (await pinned.getUrl(uri)).close();
      expect(response.statusCode, 200);
      final body = await utf8.decoder.bind(response).join();
      expect(jsonDecode(body), isA<Map>());
    } finally {
      pinned.close(force: true);
    }

    final unpinned = HttpClient();
    try {
      await expectLater(
        unpinned.getUrl(uri).then((request) => request.close()),
        throwsA(isA<IOException>()),
      );
    } finally {
      unpinned.close(force: true);
    }

    final wrongPins = CertificatePinSet.fromPem([
      '-----BEGIN CERTIFICATE-----\n${base64Encode(utf8.encode('other'))}\n-----END CERTIFICATE-----'
    ]);
    final wrong = HttpClient()
      ..badCertificateCallback = (cert, host, port) => wrongPins.allows(cert);
    try {
      await expectLater(
        wrong.getUrl(uri).then((request) => request.close()),
        throwsA(isA<IOException>()),
      );
    } finally {
      wrong.close(force: true);
    }
  }, skip: skip);

  test('عميل الـAPI المركزي: تثبيت الشهادة، الدخول، ورفض غير المثبت', () async {
    final client = CentralApiClient(
      config: CentralApiConfig([server.baseUri]),
      tokens: MemoryTokenStore(),
      verifyCertificate: pins.allows,
    );
    final health = await client.get('/api/v1/health');
    expect(health['status'], 'ok');

    final login = await client.post('/api/v1/auth/login', body: {
      'username': 'agent',
      'password': 'portal-pass',
      'deviceName': 'حاسبة المحل',
      'platform': 'windows',
    });
    expect(login['token'], isA<String>());
    expect(login['role'], 'owner');

    final unauthorized = CentralApiClient(
      config: CentralApiConfig([server.baseUri]),
      verifyCertificate: pins.allows,
    );
    await expectLater(
      unauthorized.get('/api/v1/auth/session'),
      throwsA(predicate((e) => e is CentralApiException && e.isUnauthorized)),
    );

    final wrongPins = CertificatePinSet.fromPem([
      '-----BEGIN CERTIFICATE-----\n${base64Encode(utf8.encode('other'))}\n-----END CERTIFICATE-----'
    ]);
    final untrusted = CentralApiClient(
      config: CentralApiConfig([server.baseUri]),
      verifyCertificate: wrongPins.allows,
    );
    await expectLater(untrusted.get('/api/v1/health'),
        throwsA(isA<CentralApiIdentityException>()));
  }, skip: skip);

  test('HTTP العادي لا يُقبل على منفذ TLS', () async {
    final plain = HttpClient();
    try {
      final uri = Uri(
          scheme: 'http',
          host: '127.0.0.1',
          port: server.port,
          path: '/api/v1/health');
      Object? error;
      HttpClientResponse? response;
      try {
        response = await (await plain.getUrl(uri)).close();
      } catch (e) {
        error = e;
      }
      expect(response?.statusCode, isNot(200));
      expect(error, isNotNull);
    } finally {
      plain.close(force: true);
    }
  }, skip: skip);
}

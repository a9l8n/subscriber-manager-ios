@Tags(['integration'])
library;

import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';
import 'package:wakeel_app/data/db/migration_catalog.dart';
import 'package:wakeel_app/server/agent_identity.dart';
import 'package:wakeel_app/server/api_server.dart';
import 'package:wakeel_app/server/app_server.dart';
import 'package:wakeel_app/server/domain/domain_routes.dart';
import 'package:wakeel_app/server/server_runtime.dart';

class _FakePortal implements PortalAuthenticator {
  @override
  Future<AgentIdentity> authenticate({
    required String username,
    required String password,
  }) async =>
      const AgentIdentity(portalAccountId: 'P-1', agentName: 'وكيل الاختبار');
}

void main() {
  setUpAll(() {
    sqfliteFfiInit();
    databaseFactory = databaseFactoryFfi;
  });

  late Directory dir;
  late String dbPath;
  final runtimes = <MilanoServerRuntime>[];
  final bootstraps = <AppServerBootstrap>[];

  setUp(() async {
    dir = await Directory.systemTemp.createTemp('milano_server_');
    dbPath = '${dir.path}${Platform.pathSeparator}wakeel_data_v2.db';
  });

  tearDown(() async {
    for (final bootstrap in bootstraps) {
      try {
        await bootstrap.stop();
      } catch (_) {}
    }
    bootstraps.clear();
    for (final runtime in runtimes) {
      try {
        await runtime.stop();
      } catch (_) {}
    }
    runtimes.clear();
    try {
      await dir.delete(recursive: true);
    } catch (_) {}
  });

  Future<MilanoServerRuntime> start({
    int port = 0,
    ExtraRoutesFactory? domainRoutes,
  }) async {
    final runtime = await MilanoServerRuntime.start(
      databasePath: dbPath,
      portalAuthenticator: _FakePortal(),
      port: port,
      runStartupRecovery: false,
      domainRoutes: domainRoutes,
    );
    runtimes.add(runtime);
    return runtime;
  }

  group('دورة حياة السيرفر المركزي', () {
    test('يبدأ ويطبّق الترحيلات ويقدم الصحة عبر HTTP', () async {
      final runtime = await start();
      expect(runtime.isRunning, isTrue);
      expect(runtime.port, greaterThan(0));

      final health = await runtime.health();
      expect(health.running, isTrue);
      expect(health.schemaVersion, kMigrations.last.version);
      expect(health.toJson().values.join(' '), isNot(contains('wakeel_data')));

      final http = HttpClient();
      final request = await http.getUrl(runtime.baseUri.resolve('/api/v1/health'));
      final response = await request.close();
      final body = await utf8.decoder.bind(response).join();
      expect(response.statusCode, 200);
      expect(jsonDecode(body)['data']['status'], 'ok');
      http.close(force: true);
    });

    test('مسارات النطاق تُركَّب على نفس القاعدة عبر المصنع', () async {
      final runtime = await start(
          domainRoutes: (db, clock) => centralDomainRoutes(db, clock: clock));
      final http = HttpClient();
      final request =
          await http.getUrl(runtime.baseUri.resolve('/api/v1/subscribers'));
      final response = await request.close();
      await response.drain<void>();
      // المسار موجود ويطلب مصادقة (401) وليس 404: المصنع رُكّب فعلاً.
      expect(response.statusCode, 401);
      final healthRequest =
          await http.getUrl(runtime.baseUri.resolve('/api/v1/health'));
      final healthResponse = await healthRequest.close();
      await healthResponse.drain<void>();
      expect(healthResponse.statusCode, 200);
      http.close(force: true);
    });

    test('يمنع سيرفرين على نفس القاعدة داخل العملية', () async {
      await start();
      await expectLater(
        MilanoServerRuntime.start(
          databasePath: dbPath,
          portalAuthenticator: _FakePortal(),
          port: 0,
          runStartupRecovery: false,
        ),
        throwsA(isA<ServerAlreadyRunningException>()),
      );
    });

    test('الإيقاف يحرر القفل ويسمح بالبدء من جديد، والتكرار آمن', () async {
      final first = await start();
      await first.stop();
      expect(first.isRunning, isFalse);
      await first.stop(); // لا أثر
      final second = await start();
      expect(second.isRunning, isTrue);
      expect((await second.health()).running, isTrue);
    });

    test('فشل ربط المنفذ ينظّف القفل والقاعدة', () async {
      final blocker = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      final blockerPort = blocker.port;
      try {
        await expectLater(
          start(port: blockerPort),
          throwsA(isA<SocketException>()),
        );
      } finally {
        await blocker.close(force: true);
      }
      // بعد تحرير المنفذ يجب أن يبدأ بنجاح: أي أن الفشل لم يترك قفلاً.
      final runtime = await start(port: blockerPort);
      expect(runtime.port, blockerPort);
    });

    test('السيرفر الصحي بلا أسرار ولا مسار قاعدة', () async {
      final runtime = await start();
      final json = (await runtime.health()).toJson();
      expect(json.keys, containsAll(['running', 'apiVersion', 'port', 'time']));
      final text = jsonEncode(json);
      expect(text, isNot(contains('token')));
      expect(text, isNot(contains('password')));
      expect(text, isNot(contains(dir.path)));
    });
  });

  group('قفل العملية المنفصلة', () {
    Future<Process> startHolder(String path) async {
      final process = await Process.start(
        'dart',
        ['run', 'tool/server_lock_holder.dart', path],
        runInShell: true,
        workingDirectory: Directory.current.path,
      );
      final ready = Completer<void>();
      process.stdout.transform(utf8.decoder).listen((chunk) {
        if (chunk.contains('locked') && !ready.isCompleted) ready.complete();
      });
      final errors = StringBuffer();
      process.stderr.transform(utf8.decoder).listen(errors.write);
      try {
        await ready.future.timeout(const Duration(seconds: 60));
      } catch (_) {
        process.kill();
        throw StateError('لم تحصل العملية المنفصلة على القفل: $errors');
      }
      return process;
    }

    test('عملية منفصلة تمسك القفل تمنع بدء السيرفر', () async {
      final process = await startHolder('$dbPath.server.lock');
      addTearDown(() => process.kill());
      await expectLater(start(), throwsA(isA<ServerAlreadyRunningException>()));
      process.stdin.writeln('go');
      await process.stdin.flush();
      await process.exitCode.timeout(const Duration(seconds: 30));
      final runtime = await start();
      expect(runtime.isRunning, isTrue);
    });

    test('انهيار العملية الحاملة يحرر القفل بعد إعادة التشغيل', () async {
      final process = await startHolder('$dbPath.server.lock');
      await expectLater(start(), throwsA(isA<ServerAlreadyRunningException>()));

      process.kill(); // إنهاء قسري: لا تحرير يدوي
      await process.exitCode.timeout(const Duration(seconds: 30));

      MilanoServerRuntime? runtime;
      for (var attempt = 0; attempt < 20 && runtime == null; attempt++) {
        try {
          runtime = await start();
        } on ServerAlreadyRunningException {
          await Future<void>.delayed(const Duration(milliseconds: 100));
        }
      }
      expect(runtime, isNotNull, reason: 'القفل لم يُحرر بعد الانهيار');
      expect((await runtime!.health()).running, isTrue);
    });
  });

  group('تشغيل السيرفر من التطبيق', () {
    test('loopback فقط افتراضياً ويقدم الصحة', () async {
      final bootstrap = await AppServerBootstrap.start(
        databasePath: dbPath,
        portalAuthenticator: _FakePortal(),
        port: 0,
        runStartupRecovery: false,
      );
      bootstraps.add(bootstrap);
      expect(bootstrap.isRunning, isTrue);
      expect(bootstrap.baseUri.host, '127.0.0.1');
      expect((await bootstrap.runtime.health()).running, isTrue);
    });

    test('تعريض الشبكة مرفوض قبل TLS وهوية السيرفر', () async {
      await expectLater(
        AppServerBootstrap.start(
          databasePath: dbPath,
          portalAuthenticator: _FakePortal(),
          bindAddress: InternetAddress.anyIPv4,
          port: 0,
          runStartupRecovery: false,
        ),
        throwsA(isA<NetworkExposureBlockedException>()),
      );
      await expectLater(
        AppServerBootstrap.start(
          databasePath: dbPath,
          portalAuthenticator: _FakePortal(),
          bindAddress: InternetAddress.anyIPv4,
          allowLan: true,
          port: 0,
          runStartupRecovery: false,
        ),
        throwsA(isA<NetworkExposureBlockedException>()),
      );
      // لم يُفتح شيء: يمكن بدء سيرفر loopback بعد الرفض.
      final bootstrap = await AppServerBootstrap.start(
        databasePath: dbPath,
        portalAuthenticator: _FakePortal(),
        port: 0,
        runStartupRecovery: false,
      );
      bootstraps.add(bootstrap);
      expect(bootstrap.isRunning, isTrue);
    });
  });
}

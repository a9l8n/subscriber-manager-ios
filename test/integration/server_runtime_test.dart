@Tags(['integration'])
library;

import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';
import 'package:wakeel_app/data/db/migration_catalog.dart';
import 'package:wakeel_app/server/agent_identity.dart';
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

  setUp(() async {
    dir = await Directory.systemTemp.createTemp('milano_server_');
    dbPath = '${dir.path}${Platform.pathSeparator}wakeel_data_v2.db';
  });

  tearDown(() async {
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

  Future<MilanoServerRuntime> start({int port = 0}) async {
    final runtime = await MilanoServerRuntime.start(
      databasePath: dbPath,
      portalAuthenticator: _FakePortal(),
      port: port,
      runStartupRecovery: false,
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
  });
}

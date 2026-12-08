// R14: تشغيل طويل للسيرفر المشفّر (قراءة وكتابة ودورة خلفية) مع قياس الذاكرة.
// خارج `test/` عمداً: لا يدخل بوابة الجودة. المدة من SOAK_MINUTES (افتراضي 2).
//   flutter test tool/soak/server_soak_test.dart --reporter expanded
// بيانات وبوابة وهمية بالكامل. يقيس عملية الاختبار لا ملف السيرفر المبني.
import 'dart:convert';
import 'dart:io';
import 'dart:math';

import 'package:flutter_test/flutter_test.dart';
import 'package:wakeel_app/data/crypto/key_manager.dart';
import 'package:wakeel_app/data/crypto/server_database_encryption.dart';
import 'package:wakeel_app/server/agent_identity.dart';
import 'package:wakeel_app/server/background_monitor.dart';
import 'package:wakeel_app/server/clock.dart';
import 'package:wakeel_app/server/domain/domain_routes.dart';
import 'package:wakeel_app/server/push/push_service.dart';
import 'package:wakeel_app/server/server_runtime.dart';

import '../../test/support/relational_env.dart';
import '../../test/support/synthetic_dataset.dart';

class _Portal implements PortalAuthenticator {
  @override
  Future<AgentIdentity> authenticate({
    required String username,
    required String password,
  }) async =>
      const AgentIdentity(
          portalAccountId: 'P-1', agentName: 'وكيل اختبار', partnerId: '1');
}

void main() {
  final minutes = int.tryParse(Platform.environment['SOAK_MINUTES'] ?? '') ?? 2;

  test('ثبات السيرفر $minutes دقيقة', () async {
    final env = RelationalEnv();
    await env.setUp();
    final path = env.dbPath;
    MilanoServerRuntime? runtime;
    final http = HttpClient();
    try {
      await generateSyntheticDataset(env.db,
          subscribers: 1000, transactions: 20000);
      await env.db.close();
      final encryption = ServerDatabaseEncryption(
          keys: DatabaseKeyService(MemoryKeyManager(), random: Random(1)));
      await encryption.encrypt(path);
      runtime = await MilanoServerRuntime.start(
        databasePath: path,
        portalAuthenticator: _Portal(),
        port: 0,
        encryption: encryption,
        domainRoutes: (db, clock) => centralDomainRoutes(db, clock: clock),
      );
      final monitor = BackgroundMonitor(
          db: runtime.database,
          clock: systemClock,
          push: PushService(db: runtime.database, clock: systemClock));

      final statuses = <int, int>{};
      Future<Map<String, dynamic>> call(String method, String route,
          {String? token, Object? body, String? key}) async {
        final request =
            await http.openUrl(method, runtime!.baseUri.resolve(route));
        if (token != null) {
          request.headers.set('authorization', 'Bearer $token');
        }
        if (key != null) request.headers.set('Idempotency-Key', key);
        if (body != null) {
          request.headers.contentType = ContentType.json;
          request.add(utf8.encode(jsonEncode(body)));
        }
        final response = await request.close();
        final text = await utf8.decoder.bind(response).join();
        statuses[response.statusCode] =
            (statuses[response.statusCode] ?? 0) + 1;
        return jsonDecode(text) as Map<String, dynamic>;
      }

      final login = await call('POST', '/api/v1/auth/login',
          body: {'username': 'a', 'password': 'b', 'deviceName': 'soak'});
      final token = (login['data'] as Map)['token'] as String;
      final ids = [
        for (final row in await runtime.database
            .query('subscribers', columns: ['id'], limit: 100))
          '${row['id']}'
      ];
      final random = Random(7);
      final watch = Stopwatch()..start();
      final samples = <({int second, int mb})>[];
      var cycle = 0;
      var nextSample = 0;
      while (watch.elapsed < Duration(minutes: minutes)) {
        cycle++;
        await call(
            'GET', '/api/v1/subscribers?limit=50&offset=${random.nextInt(900)}',
            token: token);
        await call('GET', '/api/v1/finance/summary', token: token);
        await call('POST', '/api/v1/finance/charges',
            token: token,
            key: 'soak-$cycle',
            body: {
              'subscriberId': ids[random.nextInt(ids.length)],
              'amount': 1000,
            });
        await monitor.tick();
        if (watch.elapsed.inSeconds >= nextSample) {
          samples.add((
            second: watch.elapsed.inSeconds,
            mb: ProcessInfo.currentRss ~/ (1024 * 1024)
          ));
          nextSample += 30;
        }
        // دون حد السيرفر (120 طلباً بالدقيقة)، وإلا قيس الرفض لا العمل.
        await Future<void>.delayed(const Duration(milliseconds: 1500));
      }

      final integrity =
          await runtime.database.rawQuery('PRAGMA integrity_check');
      // أول عُشر المدة تسخين؛ المقارنة بين متوسطي النصف الأول والأخير.
      final warm = samples.skip(max(1, samples.length ~/ 10)).toList();
      double mean(Iterable<({int second, int mb})> part) =>
          part.fold<int>(0, (a, s) => a + s.mb) / part.length;
      final first = mean(warm.take(max(1, warm.length ~/ 2)));
      final last = mean(warm.skip(warm.length ~/ 2));
      // ignore: avoid_print
      print('SOAK minutes=$minutes cycles=$cycle statuses=$statuses '
          'rssMeanFirstHalf=${first.round()} rssMeanSecondHalf=${last.round()} '
          'rssSamples=${[for (final s in samples) s.mb]}');
      expect(integrity.first.values.first, 'ok');
      expect(statuses.keys.where((s) => s >= 300), isEmpty);
      expect(monitor.lastError, isNull);
      expect(last - first, lessThan(100), reason: 'الذاكرة تتزايد');
    } finally {
      http.close(force: true);
      await runtime?.stop();
      try {
        await env.tearDown();
      } catch (_) {}
    }
  }, timeout: Timeout(Duration(minutes: minutes + 10)));
}

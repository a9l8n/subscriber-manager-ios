// حمل السيرفر المركزي على قاعدة مشفرة: 5000 مشترك و100 ألف حركة مالية.
// التشغيل: flutter test --tags perf --concurrency=1 test/perf/central_server_load_test.dart
@Tags(['perf'])
library;

import 'dart:convert';
import 'dart:io';
import 'dart:math';

import 'package:flutter_test/flutter_test.dart';
import 'package:wakeel_app/data/crypto/key_manager.dart';
import 'package:wakeel_app/data/crypto/server_database_encryption.dart';
import 'package:wakeel_app/server/agent_identity.dart';
import 'package:wakeel_app/server/domain/domain_routes.dart';
import 'package:wakeel_app/server/server_runtime.dart';

import '../support/relational_env.dart';
import '../support/synthetic_dataset.dart';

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
  test('السيرفر المشفر تحت الحمل: بدء وبحث وملخص وتزامن وإعادة تشغيل', () async {
    final env = RelationalEnv();
    await env.setUp();
    final path = env.dbPath;
    MilanoServerRuntime? runtime;
    final http = HttpClient();
    try {
      await generateSyntheticDataset(env.db,
          subscribers: 5000, transactions: 100000);
      await env.db.close();

      final encryption = ServerDatabaseEncryption(
          keys: DatabaseKeyService(MemoryKeyManager(), random: Random(1)));
      final timings = <String, int>{};
      Future<T> timed<T>(String name, Future<T> Function() action) async {
        final watch = Stopwatch()..start();
        final result = await action();
        timings[name] = watch.elapsedMilliseconds;
        return result;
      }

      await timed('encrypt_migration_ms', () => encryption.encrypt(path));

      Future<MilanoServerRuntime> start() => MilanoServerRuntime.start(
            databasePath: path,
            portalAuthenticator: _Portal(),
            port: 0,
            encryption: encryption,
            domainRoutes: (db, clock) => centralDomainRoutes(db, clock: clock),
          );
      runtime = await timed('server_start_ms', start);

      Future<(int, Map<String, dynamic>)> call(String method, String route,
          {String? token, Object? body}) async {
        final request =
            await http.openUrl(method, runtime!.baseUri.resolve(route));
        if (token != null) {
          request.headers.set('authorization', 'Bearer $token');
        }
        if (body != null) {
          request.headers.contentType = ContentType.json;
          request.write(jsonEncode(body));
        }
        final response = await request.close();
        final text = await utf8.decoder.bind(response).join();
        return (response.statusCode, jsonDecode(text) as Map<String, dynamic>);
      }

      final login = await call('POST', '/api/v1/auth/login',
          body: {'username': 'a', 'password': 'b', 'deviceName': 'load'});
      expect(login.$1, 200, reason: '${login.$2}');
      final token = (login.$2['data'] as Map)['token'] as String;

      Future<void> get(String route) async {
        final result = await call('GET', route, token: token);
        expect(result.$1, 200, reason: '$route ${result.$2}');
      }

      final search = '/api/v1/subscribers?q=${Uri.encodeQueryComponent('محمد')}';
      await timed('subscribers_page_ms',
          () => get('/api/v1/subscribers?limit=50&offset=4000'));
      await timed('subscribers_search_ms', () => get(search));
      await timed('finance_summary_ms', () => get('/api/v1/finance/summary'));
      await timed(
          'concurrent_20_search_ms',
          () => Future.wait([for (var i = 0; i < 20; i++) get(search)]));

      // انقطاع وعودة: إيقاف ثم بدء، والبيانات كما هي.
      await runtime!.stop();
      runtime = await timed('server_restart_ms', start);
      final counts = await runtime!.database
          .rawQuery('SELECT COUNT(*) AS n FROM transactions');
      expect(counts.first['n'], 100000);
      final page = await call('GET', '/api/v1/subscribers', token: token);
      expect(page.$1, 200, reason: 'الجلسة تبقى بعد إعادة التشغيل');

      // ignore: avoid_print
      print('LOAD ${jsonEncode(timings)}');
      // حدود واسعة تكشف التدهور الكبير لا تذبذب الجهاز.
      expect(timings['server_start_ms']!, lessThan(15000));
      expect(timings['subscribers_page_ms']!, lessThan(2000));
      expect(timings['subscribers_search_ms']!, lessThan(2000));
      expect(timings['finance_summary_ms']!, lessThan(15000));
      expect(timings['concurrent_20_search_ms']!, lessThan(15000));
    } finally {
      http.close(force: true);
      await runtime?.stop();
      try {
        await env.tearDown();
      } catch (_) {}
    }
  }, timeout: const Timeout(Duration(minutes: 10)));
}

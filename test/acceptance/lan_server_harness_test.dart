// حاضنة قبول ميدانية (لا تعمل إلا بـ MILANO_ACCEPT_SERVER=1): تشغّل السيرفر الحقيقي
// (MilanoApiServer + مسارات المجال) على كل الواجهات بـTLS وببوابة FTTH وهمية، لتتصل
// به أجهزة فعلية (Windows/Android) عبر الشبكة. لا تُشحن ولا تمس أي بيانات حقيقية.
@Tags(['acceptance'])
library;

import 'dart:convert';
import 'dart:io';
import 'dart:math';

import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:wakeel_app/data/import/relational_state_writer.dart';
import 'package:wakeel_app/server/agent_identity.dart';
import 'package:wakeel_app/server/api_server.dart';
import 'package:wakeel_app/server/domain/domain_routes.dart';
import 'package:wakeel_app/server/tls.dart';
import 'package:wakeel_app/services/app_state.dart';
import 'package:wakeel_app/services/ftth_api.dart';

import '../support/relational_env.dart';

class _Portal implements PortalAuthenticator {
  @override
  Future<AgentIdentity> authenticate(
      {required String username, required String password}) async {
    if (username == 'agent1' && password == 'pw-agent') {
      return const AgentIdentity(
          portalAccountId: 'P-ACC-1', agentName: 'وكيل القبول', partnerId: '1');
    }
    throw const PortalAuthException('بيانات الدخول غير صحيحة');
  }
}

void main() {
  final enabled = Platform.environment['MILANO_ACCEPT_SERVER'] == '1';
  test('تشغيل سيرفر القبول', () async {
    HttpOverrides.global = null;
    SharedPreferences.setMockInitialValues({});
    final dir = Platform.environment['MILANO_ACCEPT_DIR']!;
    final seconds =
        int.parse(Platform.environment['MILANO_ACCEPT_SECONDS'] ?? '600');
    final port = int.parse(Platform.environment['MILANO_ACCEPT_PORT'] ?? '48480');
    final tls = await ServerTlsConfig.fromPemFiles(
        certificatePath: '$dir/cert.pem', privateKeyPath: '$dir/key.pem');
    final env = RelationalEnv();
    await env.setUp();
    final seed = AppState.forTest(
      api: FtthApi(client: MockClient((_) async => http.Response('{}', 404))),
      dbName: 'accept_${DateTime.now().microsecondsSinceEpoch}.db',
    )..notifier = (id, title, body, {String payload = ''}) async {};
    await seed.loadLocal();
    await seed.importBackup({
      'version': 1,
      'customers': [
        for (final (i, n) in [(1, 'أول'), (2, 'ثان'), (3, 'ثالث')])
          {
            'id': 'C$i',
            'portalSubscriptionId': 'S$i',
            'username': 'user$i',
            'name': n,
            'openingDebt': i * 10000.0,
            'ledgerV': 1,
            'debt': i * 10000.0,
          }
      ],
      'transactions': <Map<String, dynamic>>[],
      'closedPeriods': <Map<String, dynamic>>[],
      'settings': <String, dynamic>{},
    }, merge: false);
    seed.subs = [
      for (final i in [1, 2, 3])
        {
          'self': {'id': 'S$i'},
          'username': 'user$i',
          'customer': {'displayValue': 'مشترك $i'},
        }
    ];
    await env.db.transaction((txn) => const RelationalStateWriter()
        .write(txn, seed.exportBackup(), sourceFingerprint: 'accept'));
    for (final item in seed.subs) {
      await env.db.insert('portal_subscriptions', {
        'subscription_id': (item['self'] as Map)['id'],
        'username': item['username'],
        'raw_json': jsonEncode(item),
        'synced_at': '2026-01-10T09:00:00Z',
      });
    }
    final server = MilanoApiServer(
      db: env.db,
      portalAuthenticator: _Portal(),
      random: Random.secure(),
      extraRoutes: centralDomainRoutes(env.db),
      securityContext: tls.context,
      bindAddress: InternetAddress.anyIPv4,
      port: port,
    );
    await server.start();
    File('$dir/READY').writeAsStringSync('port=${server.port}\n');
    // ignore: avoid_print
    print('ACCEPT-SERVER-READY https port ${server.port}');
    await Future<void>.delayed(Duration(seconds: seconds));
    await server.close();
    await env.tearDown();
  }, skip: enabled ? false : 'حاضنة يدوية', timeout: const Timeout(Duration(hours: 1)));
}

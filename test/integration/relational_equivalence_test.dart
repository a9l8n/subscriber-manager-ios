// M2: تشغيل حالات M0 الاصطناعية عبر المستودعات العلائقية ومقارنة البصمة
// المالية بالملفات الذهبية الحالية (بلا إعادة توليد).
@Tags(['integration'])
library;

import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:wakeel_app/data/adapters/legacy_state_projector.dart';
import 'package:wakeel_app/services/app_state.dart';
import 'package:wakeel_app/services/ftth_api.dart';

import '../support/financial_fingerprint.dart';
import '../support/financial_fixtures.dart';
import '../support/relational_env.dart';

int _dbSeq = 0;

Future<AppState> _openFresh() async {
  final s = AppState.forTest(
    api: FtthApi(client: MockClient((_) async => http.Response('{}', 404))),
    dbName: 'm2_eq_${DateTime.now().microsecondsSinceEpoch}_${_dbSeq++}.db',
  );
  s.notifier = (id, title, body, {String payload = ''}) async {};
  await s.loadLocal();
  return s;
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  const projector = LegacyStateProjector();
  final golden = Map<String, dynamic>.from(
    jsonDecode(
            File('test/fixtures/financial_fingerprints.golden.json')
                .readAsStringSync()) as Map,
  );

  for (final fixture in financialFixtures.entries) {
    test('تكافؤ علائقي: ${fixture.key}', () async {
      final env = RelationalEnv();
      await env.setUp();
      addTearDown(env.tearDown);

      await env.seed(fixture.value());
      final projected = await env.read(projector.project);

      final app = await _openFresh();
      await app.importBackup(projected, merge: false);
      final fingerprint = captureFinancialFingerprint(app);

      expect(golden.containsKey(fixture.key), isTrue);
      final diff = financialDiff(golden[fixture.key], fingerprint);
      expect(diff, isEmpty,
          reason:
              'اختلاف عن البصمة الذهبية في ${fixture.key}:\n${diff.take(40).join('\n')}');
    });
  }
}

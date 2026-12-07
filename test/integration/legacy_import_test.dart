// M3: استيراد القاعدة القديمة (للقراءة فقط) إلى القاعدة العلائقية، والتحقق من
// البصمات الذهبية الـ16 والإكمال غير المالي، بلا إعادة توليد أي بصمة.
@Tags(['integration'])
library;

import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';
import 'package:wakeel_app/data/adapters/legacy_state_projector.dart';
import 'package:wakeel_app/data/db/migration_catalog.dart';
import 'package:wakeel_app/data/import/legacy_importer.dart';
import 'package:wakeel_app/data/import/legacy_source.dart';
import 'package:wakeel_app/services/app_state.dart';
import 'package:wakeel_app/services/ftth_api.dart';

import '../support/financial_fingerprint.dart';
import '../support/financial_fixtures.dart';
import '../support/relational_env.dart';

int _dbSeq = 0;

Future<AppState> _openFreshApp() async {
  final s = AppState.forTest(
    api: FtthApi(client: MockClient((_) async => http.Response('{}', 404))),
    dbName: 'm3_app_${DateTime.now().microsecondsSinceEpoch}_${_dbSeq++}.db',
  );
  s.notifier = (id, title, body, {String payload = ''}) async {};
  await s.loadLocal();
  return s;
}

/// قاعدة قديمة اصطناعية بنفس مخطط التطبيق (app_state + app_backup_history).
Future<String> _createLegacyDb(
  Directory dir,
  Map<String, dynamic> state, {
  String name = 'legacy.db',
}) async {
  final path = '${dir.path}${Platform.pathSeparator}$name';
  final db = await databaseFactory.openDatabase(
    path,
    options: OpenDatabaseOptions(singleInstance: false),
  );
  await db.execute(
      'CREATE TABLE app_state (id TEXT PRIMARY KEY, json TEXT NOT NULL, updated_at TEXT NOT NULL)');
  await db.execute(
      'CREATE TABLE app_backup_history (id INTEGER PRIMARY KEY AUTOINCREMENT, json TEXT NOT NULL, created_at TEXT NOT NULL)');
  await db.insert('app_state', {
    'id': 'app',
    'json': jsonEncode(state),
    'updated_at': '2026-01-01T00:00:00.000Z',
  });
  await db.close();
  return path;
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  late RelationalEnv env;
  final golden = Map<String, dynamic>.from(
    jsonDecode(
            File('test/fixtures/financial_fingerprints.golden.json')
                .readAsStringSync()) as Map,
  );

  setUp(() async {
    env = RelationalEnv();
    await env.setUp();
  });
  tearDown(() => env.tearDown());

  for (final fixture in financialFixtures.entries) {
    test('استيراد قديم: ${fixture.key}', () async {
      final state = fixture.value();
      final sourcePath = await _createLegacyDb(env.dir, state);
      final beforeHash = await LegacySource.sha256Hex(
          await File(sourcePath).readAsBytes());

      final importer =
          LegacyImporter(source: LegacySource(sourcePath), target: env.db);

      final dry = await importer.dryRun();
      expect(dry.dryRun, isTrue);
      expect(dry.completed, isFalse);
      expect(dry.warnings, isEmpty,
          reason: 'تحذيرات غير متوقعة: ${dry.warnings}');
      expect(await env.db.query('transactions'), isEmpty,
          reason: 'التقرير الجاف كتب بيانات');

      final report = await importer.run();
      expect(report.completed, isTrue);
      expect(report.integrity, 'ok');
      expect(report.foreignKeyViolations, 0);
      expect(report.importRunId, isNotNull);
      expect(report.schemaVersion, kMigrations.last.version);

      final projected = await env.read(const LegacyStateProjector().project);
      final app = await _openFreshApp();
      await app.importBackup(projected, merge: false);
      final fingerprint = captureFinancialFingerprint(app);

      final diff = financialDiff(golden[fixture.key], fingerprint);
      expect(diff, isEmpty,
          reason:
              'اختلاف مالي عن البصمة الذهبية في ${fixture.key}:\n${diff.take(30).join('\n')}');

      // المصدر لم يتغيّر بايتاً واحداً.
      expect(
          await LegacySource.sha256Hex(await File(sourcePath).readAsBytes()),
          beforeHash);

      // إعادة الاستيراد لا تكتب شيئاً ولا تكرر.
      final txCount = (await env.db.query('transactions')).length;
      final again = await importer.run();
      expect(again.alreadyImported, isTrue);
      expect((await env.db.query('transactions')).length, txCount);
      expect((await env.db.query('import_runs')).length, 1);
    });
  }
}

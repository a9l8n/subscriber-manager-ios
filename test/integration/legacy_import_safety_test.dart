// M3: حواف الاستيراد — قاعدة فارغة، مصدر تالف، تكرار، تعارض، انقطاع، فشل كتابة،
// سجلات يتيمة/مكررة، استبعاد الأسرار، ثبات المصدر، وبيانات WAL الملتزمة.
@Tags(['integration'])
library;

import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';
import 'package:wakeel_app/data/adapters/legacy_state_projector.dart';
import 'package:wakeel_app/data/import/legacy_importer.dart';
import 'package:wakeel_app/data/import/legacy_source.dart';
import 'package:wakeel_app/services/finance/closed_period_compat.dart';

import '../support/financial_fixtures.dart';
import '../support/relational_env.dart';

Map<String, dynamic> _emptyState() => {
      'version': 1,
      'customers': <Object>[],
      'transactions': <Object>[],
      'closedPeriods': <Object>[],
      'settings': <String, dynamic>{},
    };

Future<String> _writeLegacyDb(
  Directory dir,
  Map<String, dynamic> state, {
  String name = 'legacy.db',
  String? rawJson,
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
    'json': rawJson ?? jsonEncode(state),
    'updated_at': '2026-01-01T00:00:00.000Z',
  });
  await db.close();
  return path;
}

Future<String> _dumpAll(Database db) async {
  final out = StringBuffer();
  final tables = await db.rawQuery(
      "SELECT name FROM sqlite_master WHERE type='table' AND name NOT LIKE 'sqlite_%'");
  for (final table in tables) {
    final name = '${table['name']}';
    for (final row in await db.query(name)) {
      out.writeln(jsonEncode(row));
    }
  }
  return out.toString();
}

Object? _sort(Object? value) {
  if (value is Map) {
    final keys = value.keys
        .where((k) => value[k] != null && '${value[k]}' != '')
        .map((k) => '$k')
        .toList()
      ..sort();
    return {for (final k in keys) k: _sort(value[k])};
  }
  if (value is List) {
    final items = [for (final v in value) _sort(v)];
    items.sort((a, b) => jsonEncode(a).compareTo(jsonEncode(b)));
    return items;
  }
  if (value is num) return value.toDouble();
  return value;
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  late RelationalEnv env;
  setUp(() async {
    env = RelationalEnv();
    await env.setUp();
  });
  tearDown(() => env.tearDown());

  LegacyImporter importer(
    String sourcePath, {
    Database? target,
    void Function(String, int, int)? onProgress,
  }) =>
      LegacyImporter(
        source: LegacySource(sourcePath),
        target: target ?? env.db,
        onProgress: onProgress,
      );

  test('قاعدة قديمة فارغة: نجاح بلا أي صف مالي', () async {
    final source = await _writeLegacyDb(env.dir, _emptyState());
    final report = await importer(source).run();
    expect(report.completed, isTrue);
    expect(report.counts['customers'], 0);
    expect(report.counts['transactions'], 0);
    expect(await env.db.query('transactions'), isEmpty);
    expect(await env.db.query('import_runs'), hasLength(1));
    expect(report.integrity, 'ok');
  });

  test('مصدر تالف يُرفض ولا يكتب شيئاً', () async {
    final bad = await _writeLegacyDb(env.dir, const {}, rawJson: '{not json');
    await expectLater(
        importer(bad).run(), throwsA(isA<LegacySourceCorrupted>()));
    expect(await env.db.query('import_runs'), isEmpty);
    expect(await env.db.query('transactions'), isEmpty);

    final notMap = await _writeLegacyDb(env.dir, const {},
        name: 'array.db', rawJson: '[1,2,3]');
    await expectLater(
        importer(notMap).run(), throwsA(isA<LegacySourceCorrupted>()));
    expect(await env.db.query('import_runs'), isEmpty);
  });

  test('تعارض النسخ: لا كتابة فوق استيراد سابق', () async {
    final first = await _writeLegacyDb(env.dir, financialFixtures['local_ledger']!(),
        name: 'first.db');
    await importer(first).run();
    final count = (await env.db.query('transactions')).length;

    final second = await _writeLegacyDb(
        env.dir, financialFixtures['portal_only']!(),
        name: 'second.db');
    await expectLater(importer(second).run(),
        throwsA(isA<ConflictingLegacySnapshot>()));
    expect((await env.db.query('transactions')).length, count);
    expect(await env.db.query('import_runs'), hasLength(1));
  });

  test('هدف فيه بيانات مالية بلا استيراد مطابق يُرفض', () async {
    await env.db.insert('subscribers', {
      'id': 'manual',
      'legacy_seq': 0,
      'raw_json': '{}',
      'created_at': '',
      'updated_at': '',
    });
    final source = await _writeLegacyDb(env.dir, _emptyState());
    await expectLater(
        importer(source).run(), throwsA(isA<TargetDatabaseNotEmpty>()));
  });

  test('انقطاع أثناء الاستيراد: تراجع كامل ثم نجاح', () async {
    final source =
        await _writeLegacyDb(env.dir, financialFixtures['local_ledger']!());
    await expectLater(
      importer(source, onProgress: (stage, done, total) {
        if (stage == 'transaction' && done == 3) {
          throw StateError('انقطاع مُحاكى');
        }
      }).run(),
      throwsStateError,
    );
    expect(await env.db.query('transactions'), isEmpty);
    expect(await env.db.query('import_runs'), isEmpty);
    expect(await env.db.query('operations'), isEmpty);

    final report = await importer(source).run();
    expect(report.completed, isTrue);
    expect(await env.db.query('transactions'), isNotEmpty);
  });

  test('فشل كتابة (هدف للقراءة فقط) ظاهر ولا يترك أثراً', () async {
    final source =
        await _writeLegacyDb(env.dir, financialFixtures['local_ledger']!());
    await env.db.close();
    final readOnly = await databaseFactory.openDatabase(
      env.dbPath,
      options: OpenDatabaseOptions(readOnly: true, singleInstance: false),
    );
    addTearDown(readOnly.close);

    await expectLater(
        importer(source, target: readOnly).run(),
        throwsA(isA<DatabaseException>()));

    final writable = await databaseFactory.openDatabase(
      env.dbPath,
      options: OpenDatabaseOptions(singleInstance: false),
    );
    addTearDown(writable.close);
    expect(await writable.query('transactions'), isEmpty);
    expect(await writable.query('import_runs'), isEmpty);

    final report = await importer(source, target: writable).run();
    expect(report.completed, isTrue);
  });

  test('سجلات مكررة ويتيمة وبلا معرّف: تُحفظ ولا تُهمل', () async {
    final state = {
      'version': 1,
      'customers': [
        {'id': 'C1', 'portalSubscriptionId': 'S1', 'username': 'u1'},
        {'id': 'C1', 'portalSubscriptionId': 'S1', 'username': 'u1'},
      ],
      'transactions': [
        {'id': 'T1', 'opId': 'dup', 'type': 'income', 'amount': 1000, 'customerId': 'C1'},
        {'id': 'T2', 'opId': 'dup', 'type': 'income', 'amount': 1000, 'customerId': 'C1'},
        {'id': '', 'opId': '', 'type': 'charge', 'amount': 500, 'customerId': 'C1'},
      ],
      'closedPeriods': <Object>[],
      'settings': {
        'ftthHistory': [
          {'id': 'H1', 'subId': 'local:GHOST', 'type': 'charge', 'amount': 7000},
        ],
      },
    };
    final source = await _writeLegacyDb(env.dir, state);
    final report = await importer(source).run();
    expect(report.completed, isTrue);
    expect((await env.db.query('transactions')).length, 4);
    final dupGroups = await env.read((s) => s.rawQuery('''
      SELECT op_id, COUNT(*) AS n FROM transactions
      WHERE op_id <> '' GROUP BY op_id HAVING COUNT(*) > 1
    '''));
    expect(dupGroups, hasLength(1));
    expect(dupGroups.single['op_id'], 'dup');
    final orphans =
        await env.read((s) => s.rawQuery('SELECT * FROM dq_orphan_transactions'));
    expect(orphans, hasLength(1));

    final projected = await env.read(const LegacyStateProjector().project);
    expect((projected['transactions'] as List).length, 3);
    expect((projected['settings'] as Map)['ftthHistory'], hasLength(1));
  });

  test('الأسرار مستبعدة من القاعدة والتقرير', () async {
    const secrets = [
      'SYNTHETIC-SECRET-PORTAL',
      'SYNTHETIC-SECRET-REFRESH',
      'SYNTHETIC-SECRET-ACCESS',
      'SYNTHETIC-SECRET-CARD',
      'SYNTHETIC-SECRET-API',
    ];
    final state = {
      'version': 1,
      'customers': [
        {
          'id': 'C1',
          'name': 'مشترك تجريبي',
          'portalSubscriptionId': 'S1',
          'secretNote': secrets[0],
        }
      ],
      'transactions': [
        {
          'id': 'T1',
          'opId': 'op-1',
          'type': 'income',
          'amount': 1000,
          'customerId': 'C1',
          'cardNumber': secrets[3],
          'apiToken': secrets[4],
          'safeField': 'keep-me',
        }
      ],
      'closedPeriods': <Object>[],
      'settings': {
        'portalPassword': secrets[0],
        'googleRefreshToken': secrets[1],
        'accessToken': secrets[2],
        'prices': {'Basic': 35000},
        'safeSetting': 'keep-setting',
      },
    };
    final source = await _writeLegacyDb(env.dir, state);
    final report = await importer(source).run();
    expect(report.completed, isTrue);

    final dump = await _dumpAll(env.db);
    for (final secret in secrets) {
      expect(dump, isNot(contains(secret)), reason: 'تسرّب سرّ إلى القاعدة');
      expect(jsonEncode(report.toJson()), isNot(contains(secret)));
    }
    expect(report.skippedSecretKeys,
        containsAll(['portalPassword', 'googleRefreshToken', 'accessToken']));

    final prices = await env.read((s) => s.first('settings',
        where: 'key = ?', whereArgs: ['prices']));
    expect(prices, isNotNull);
    final projected = await env.read(const LegacyStateProjector().project);
    final tx = (projected['transactions'] as List).cast<Map>().single;
    expect(tx['safeField'], 'keep-me');
  });

  test('المصدر يبقى دون تغيير بايتاً واحداً', () async {
    final source =
        await _writeLegacyDb(env.dir, financialFixtures['settings_and_flags']!());
    final before = await LegacySource.sha256Hex(await File(source).readAsBytes());
    await importer(source).run();
    final after = await LegacySource.sha256Hex(await File(source).readAsBytes());
    expect(after, before);
  });

  test('WAL: قراءة الصفحات الملتزمة داخل لقطة واحدة', () async {
    final path = '${env.dir.path}${Platform.pathSeparator}wal.db';
    final writer = await databaseFactory.openDatabase(
      path,
      options: OpenDatabaseOptions(singleInstance: false),
    );
    addTearDown(writer.close);
    await writer.execute('PRAGMA journal_mode = WAL');
    await writer.execute(
        'CREATE TABLE app_state (id TEXT PRIMARY KEY, json TEXT NOT NULL, updated_at TEXT NOT NULL)');
    await writer.insert('app_state', {
      'id': 'app',
      'json': jsonEncode({
        ..._emptyState(),
        'settings': {'walMarker': 'visible'},
      }),
      'updated_at': 'now',
    });
    final dbBefore = await LegacySource.sha256Hex(await File(path).readAsBytes());
    final walFile = File('$path-wal');
    final walBefore = await walFile.exists()
        ? await LegacySource.sha256Hex(await walFile.readAsBytes())
        : '';

    final snapshot = await LegacySource(path).readSnapshot();
    expect((snapshot.state['settings'] as Map)['walMarker'], 'visible');

    expect(await LegacySource.sha256Hex(await File(path).readAsBytes()), dbBefore);
    final walAfter = await walFile.exists()
        ? await LegacySource.sha256Hex(await walFile.readAsBytes())
        : '';
    expect(walAfter, walBefore, reason: 'الاستيراد عدّل ملف WAL');
  });

  test('بيانات جزئية غير صالحة تُحجر ولا تُفقد', () async {
    final state = {
      'version': 1,
      'customers': [
        {'id': 'C1', 'name': 'صالح'},
        'عنصر ليس خريطة',
        {'name': 'بلا معرّف'},
      ],
      'transactions': [
        {'id': 'T1', 'type': 'income', 'amount': 1000},
        'حركة غير صالحة',
      ],
      'closedPeriods': <Object>[],
      'settings': <String, dynamic>{},
    };
    final source = await _writeLegacyDb(env.dir, state);
    final report = await importer(source).run();
    expect(report.completed, isTrue);
    expect(report.warnings, isNotEmpty);
    expect((await env.db.query('import_quarantine')).length, greaterThanOrEqualTo(3));
    expect((await env.db.query('subscribers')), hasLength(1));
    expect((await env.db.query('transactions')), hasLength(1));
  });

  test('أسماء مديني الدورة المقفلة محفوظة', () async {
    final state = {
      'version': 1,
      'customers': <Object>[],
      'transactions': <Object>[],
      'closedPeriods': [
        {
          'id': 'legacy-1',
          'label': 'حساب تجريبي',
          'from': '2025-12-01',
          'to': '2025-12-20',
          'summary': {'income': 1000, 'expense': 100, 'net': 900, 'debt': 5000},
          'debts': [
            {'customerId': 'X1', 'name': 'مدين تجريبي', 'debt': 5000},
          ],
        }
      ],
      'settings': <String, dynamic>{},
    };
    final source = await _writeLegacyDb(env.dir, state);
    await importer(source).run();

    final debtors = await env.read((s) => s.query('closed_period_debtors'));
    expect(debtors.single['name'], 'مدين تجريبي');

    final projected = await env.read(const LegacyStateProjector().project);
    final before = normalizeClosedPeriod(
        Map<String, dynamic>.from((state['closedPeriods'] as List).single as Map));
    final after = normalizeClosedPeriod(Map<String, dynamic>.from(
        (projected['closedPeriods'] as List).single as Map));
    expect(jsonEncode(_sort(after)), jsonEncode(_sort(before)));
  });
}

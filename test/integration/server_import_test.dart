// نقل بيانات التطبيق القديم إلى قاعدة السيرفر المشفّرة (بيانات اصطناعية فقط).
@Tags(['integration'])
library;

import 'dart:convert';
import 'dart:io';
import 'dart:math';

import 'package:flutter_test/flutter_test.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';
import 'package:wakeel_app/data/crypto/key_manager.dart';
import 'package:wakeel_app/data/crypto/server_database_encryption.dart';
import 'package:wakeel_app/data/finance/financial_dashboard.dart';
import 'package:wakeel_app/data/import/legacy_importer.dart';
import 'package:wakeel_app/data/import/legacy_source.dart';
import 'package:wakeel_app/server/server_cli.dart';
import 'package:wakeel_app/server/server_import.dart';
import 'package:wakeel_app/services/finance/finance_time.dart';

Map<String, dynamic> _state({int ledgerV = 1, double amount = 4000}) => {
      'version': 1,
      'customers': [
        {
          'id': 'C1',
          'name': 'اسم اصطناعي',
          'openingDebt': 10000,
          'ledgerV': ledgerV,
          'debt': 10000,
        }
      ],
      'transactions': [
        {
          'id': '1',
          'type': 'income',
          'amount': amount,
          'customerId': 'C1',
          'createdAt': '2026-01-10T10:00:00+03:00',
        }
      ],
      'closedPeriods': <Object>[],
      'settings': {
        'ftthFatCache': {'C1': 'FAT-1'},
      },
    };

void main() {
  late Directory dir;
  late String target;
  final encryption = ServerDatabaseEncryption(
      keys: DatabaseKeyService(MemoryKeyManager(), random: Random(7)));

  setUpAll(() {
    sqfliteFfiInit();
    databaseFactory = databaseFactoryFfi;
  });

  setUp(() async {
    dir = await Directory.systemTemp.createTemp('milano_import_');
    target = '${dir.path}${Platform.pathSeparator}server.db';
  });

  tearDown(() async {
    try {
      await dir.delete(recursive: true);
    } catch (_) {}
  });

  Future<String> legacy(Map<String, dynamic> state,
      {String name = 'legacy.db'}) async {
    final path = '${dir.path}${Platform.pathSeparator}$name';
    final db = await databaseFactory.openDatabase(path,
        options: OpenDatabaseOptions(singleInstance: false));
    await db.execute(
        'CREATE TABLE app_state (id TEXT PRIMARY KEY, json TEXT NOT NULL, updated_at TEXT NOT NULL)');
    await db.insert('app_state', {
      'id': 'app',
      'json': jsonEncode(state),
      'updated_at': '2026-01-01T00:00:00.000Z',
    });
    await db.close();
    return path;
  }

  Future<String> milano() async {
    final file = File('${dir.path}${Platform.pathSeparator}milano.json');
    await file.writeAsString(jsonEncode({
      'consents': {
        'C1': {'status': 'granted'}
      },
      'outbox': [
        {
          'opId': 'm1',
          'subscriberId': 'C1',
          'status': 'queued',
          'text': 'نص اصطناعي',
        }
      ],
    }));
    return file.path;
  }

  Future<T> opened<T>(Future<T> Function(Database db) action) async {
    final database = await encryption.open(target);
    try {
      return await action(database.db);
    } finally {
      await database.close();
    }
  }

  ServerImport importer() => ServerImport(encryption: encryption);

  test('الفحص لا ينشئ قاعدة ولا يكتب شيئاً', () async {
    final source = await legacy(_state());

    final result =
        await importer().run(sourcePath: source, databasePath: target);

    expect(result.applied, isFalse);
    expect(result.counts['transactions'], 1);
    expect(await File(target).exists(), isFalse);
  });

  test('النقل إلى قاعدة مشفّرة يطابق الأرقام ولا يغيّر المصدر', () async {
    final source = await legacy(_state());
    final before = await File(source).readAsBytes();

    final result = await importer().run(
        sourcePath: source,
        databasePath: target,
        milanoJsonPath: await milano(),
        apply: true);

    expect(result.applied, isTrue);
    expect(result.heldMessages, 1);
    expect(await File(source).readAsBytes(), before);
    expect(await ServerDatabaseEncryption.inspect(target),
        ServerDatabaseState.encrypted);
    await opened((db) async {
      final summary =
          await FinancialDashboard(db).summary(FinRange.monthOf('2026-01'));
      expect(summary.payments, 4000);
      expect((await db.query('wa_outbox')).single['status'], 'needs_review');
      expect((await db.query('subscriber_network')).single['fat_id'], 'FAT-1');
    });
  });

  test('إعادة الأمر لا تكرر، ومصدر مختلف يُرفض', () async {
    final source = await legacy(_state());
    await importer()
        .run(sourcePath: source, databasePath: target, apply: true);

    final again = await importer()
        .run(sourcePath: source, databasePath: target, apply: true);
    expect(again.alreadyImported, isTrue);

    final other = await legacy(_state(amount: 1), name: 'other.db');
    await expectLater(
        importer().run(sourcePath: other, databasePath: target, apply: true),
        throwsA(isA<ConflictingLegacySnapshot>()));
    await opened((db) async =>
        expect(await db.query('transactions'), hasLength(1)));
  });

  test('مصدر لم يكمل ترحيل أرصدته يُرفض قبل أي كتابة', () async {
    final source = await legacy(_state(ledgerV: 0));

    await expectLater(
        importer().run(sourcePath: source, databasePath: target, apply: true),
        throwsA(isA<ServerImportRefused>()
            .having((e) => e.code, 'code', 'unmigrated-ledger')));
    expect(await File(target).exists(), isFalse);
  });

  test('ملف واتساب تالف أو هدف نصي أو مصدر هو الهدف: رفض', () async {
    final source = await legacy(_state());
    Matcher refused(String code) =>
        throwsA(isA<ServerImportRefused>().having((e) => e.code, 'code', code));

    final broken = File('${dir.path}${Platform.pathSeparator}bad.json');
    await broken.writeAsString('{');
    await expectLater(
        importer().run(
            sourcePath: source,
            databasePath: target,
            milanoJsonPath: broken.path,
            apply: true),
        refused('milano-json'));
    expect(await File(target).exists(), isFalse);

    await expectLater(
        importer().run(sourcePath: source, databasePath: source, apply: true),
        refused('source-is-target'));

    final plain = await legacy(_state(), name: 'plain-target.db');
    await expectLater(
        importer().run(sourcePath: source, databasePath: plain, apply: true),
        refused('plaintext-target'));
  });

  test('مصدر غير موجود يفشل', () async {
    await expectLater(
        importer().run(
            sourcePath: '${dir.path}${Platform.pathSeparator}none.db',
            databasePath: target),
        throwsA(isA<LegacySourceException>()));
  });

  test('سطر الأوامر: فحص افتراضاً وقاعدة مسماة إلزاماً', () {
    ServerCliConfig parse(List<String> args) => (parseServerCli(args,
            defaultDatabasePath: 'default.db', environment: const {})
        as ServerCliRun)
        .config;

    final dry = parse(['--database', 's.db', '--import-legacy', 'a.db']);
    expect(dry.importLegacyPath, 'a.db');
    expect(dry.confirmImport, isFalse);
    expect(() => parse(['--import-legacy', 'a.db']),
        throwsA(isA<ServerCliUsageException>()));
    expect(() => parse(['--database', 's.db', '--confirm-import']),
        throwsA(isA<ServerCliUsageException>()));
  });
}

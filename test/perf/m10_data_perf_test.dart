// M10: قياسات أداء قابلة للتكرار على بيانات اصطناعية كبيرة.
// تُشغَّل بالأمر:
//   powershell -ExecutionPolicy Bypass -File tool/db_test_env.ps1 --tags perf test/perf/m10_data_perf_test.dart
@Tags(['perf'])
library;

import 'dart:convert';
import 'dart:io';
import 'dart:isolate';

import 'package:flutter_test/flutter_test.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';
import 'package:wakeel_app/data/access/read_session.dart';
import 'package:wakeel_app/data/adapters/legacy_state_projector.dart';
import 'package:wakeel_app/data/backup/database_backup_service.dart';
import 'package:wakeel_app/data/backup/restore_service.dart';
import 'package:wakeel_app/data/db/database.dart';
import 'package:wakeel_app/data/db/migration_catalog.dart';
import 'package:wakeel_app/data/db/migration_runner.dart';
import 'package:wakeel_app/data/db/unit_of_work.dart';
import 'package:wakeel_app/data/import/legacy_importer.dart';
import 'package:wakeel_app/data/import/legacy_source.dart';
import 'package:wakeel_app/data/finance/financial_dashboard.dart';
import 'package:wakeel_app/data/repositories/closed_period_repository.dart';

import '../support/relational_env.dart';
import '../support/synthetic_dataset.dart';

class _Stats {
  const _Stats(this.median, this.p95);
  final double median;
  final double p95;
}

Future<_Stats> _measure(Future<void> Function() action, {int runs = 5}) async {
  final values = <double>[];
  for (var i = 0; i < runs; i++) {
    final watch = Stopwatch()..start();
    await action();
    watch.stop();
    values.add(watch.elapsedMicroseconds / 1000);
  }
  values.sort();
  double at(double p) =>
      values[((values.length - 1) * p).ceil().clamp(0, values.length - 1)];
  return _Stats(at(0.5), at(0.95));
}

/// كاتب في عزل مستقل لقياس التنازع.
Future<void> _benchWriter(List<Object?> args) async {
  final out = args[0] as SendPort;
  final path = args[1] as String;
  final count = args[2] as int;
  sqfliteFfiInit();
  final db = await databaseFactoryFfi.openDatabase(
    path,
    options: OpenDatabaseOptions(
      singleInstance: false,
      onConfigure: (db) async {
        await db.rawQuery('PRAGMA busy_timeout = 5000');
      },
    ),
  );
  try {
    for (var i = 0; i < count; i++) {
      await db.insert('settings', {
        'key': 'bench-write-$i',
        'value_json': '1',
        'updated_at': 'now',
        'revision': 0,
      });
    }
    out.send('done');
  } finally {
    await db.close();
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  setUpAll(() {
    sqfliteFfiInit();
    databaseFactory = databaseFactoryFfi;
  });

  final report = <Map<String, dynamic>>[];
  void record(int subscribers, int transactions, String metric, _Stats stats) {
    report.add({
      'subscribers': subscribers,
      'transactions': transactions,
      'metric': metric,
      'medianMs': double.parse(stats.median.toStringAsFixed(3)),
      'p95Ms': double.parse(stats.p95.toStringAsFixed(3)),
    });
  }

  test('M10: مقاسات المشتركين والاستعلامات', () async {
    const sizes = [
      (100, 2000),
      (1000, 20000),
      (5000, 100000),
      (10000, 100000),
    ];
    for (final (subs, txs) in sizes) {
      final env = RelationalEnv();
      await env.setUp();
      try {
        final info = await generateSyntheticDataset(
          env.db,
          subscribers: subs,
          transactions: txs,
          ontReadings: subs,
          notifications: subs,
          waMessages: subs,
        );
        final db = env.db;
        final fatCount = (subs ~/ 50).clamp(1, 200).toInt();
        for (var i = 0; i < subs; i++) {
          final sub = 'C${i.toString().padLeft(6, '0')}';
          await db.insert(
            'subscriber_network',
            {
              'subscriber_id': sub,
              'fat_id': 'FAT-${i % fatCount}',
              'zone': 'Z${i % 10}',
              'revision': 1,
              'updated_at': 'now',
            },
            conflictAlgorithm: ConflictAlgorithm.replace,
          );
        }

        // دورات مقفلة لقياس إسقاط الحالة وإزالة N+1.
        final closedCount = (subs ~/ 10).clamp(1, 500);
        for (var i = 0; i < closedCount; i++) {
          final id = 'cp-$i';
          await db.insert('closed_periods', {
            'id': id,
            'kind': 'cycle',
            'month': '2025-0${(i % 9) + 1}',
            'cycle_from': '2025-01-01T00:00:00.000Z',
            'cycle_to': '2025-02-01T00:00:00.000Z',
            'closed_at': '2025-02-01T00:00:01.000Z',
            'collected': 1000.0,
            'expenses': 100.0,
            'raw_json': '{}',
          });
          await db.insert('closed_period_debtors', {
            'period_id': id,
            'subscriber_id': 'C000001',
            'debt': 1000.0,
            'name': 'مدين $i',
          });
          await db.insert('closed_period_uids', {'period_id': id, 'uid': 'u$i'});
        }

        record(subs, txs, 'dataset_generation',
            _Stats(info.generationMs, info.generationMs));

        var openStats = await _measure(() async {
          final conn = await openDatabase(env.dbPath, singleInstance: false);
          await conn.close();
        });
        record(subs, txs, 'open_connection', openStats);

        record(
            subs,
            txs,
            'load_subscribers',
            await _measure(() async {
              await db.query('subscribers', orderBy: 'legacy_seq ASC');
            }));

        record(
            subs,
            txs,
            'search_name_arabic',
            await _measure(() async {
              await db.query('subscribers',
                  where: 'name LIKE ?', whereArgs: ['%محمد%'], limit: 50);
            }));
        record(
            subs,
            txs,
            'search_name_english',
            await _measure(() async {
              await db.query('subscribers',
                  where: 'name LIKE ?', whereArgs: ['%John%'], limit: 50);
            }));
        record(
            subs,
            txs,
            'search_phone_exact',
            await _measure(() async {
              await db.query('subscribers',
                  where: 'phone = ?', whereArgs: ['07700000042'], limit: 50);
            }));
        record(
            subs,
            txs,
            'search_username_exact',
            await _measure(() async {
              await db.query('subscribers',
                  where: 'username = ?', whereArgs: ['user42'], limit: 50);
            }));
        record(
            subs,
            txs,
            'search_fat',
            await _measure(() async {
              await db.query('subscriber_network',
                  where: 'fat_id = ?', whereArgs: ['FAT-7'], limit: 50);
            }));
        record(
            subs,
            txs,
            'filter_suspended',
            await _measure(() async {
              await db.query('subscribers',
                  where: 'suspended = 1', limit: 100);
            }));
        record(
            subs,
            txs,
            'sort_name_page',
            await _measure(() async {
              await db.query('subscribers',
                  orderBy: 'name ASC', limit: 50);
            }));
        record(
            subs,
            txs,
            'pagination_keyset',
            await _measure(() async {
              var cursor = 0;
              for (var page = 0; page < 20; page++) {
                final rows = await db.query('subscribers',
                    where: 'legacy_seq > ?',
                    whereArgs: [cursor],
                    orderBy: 'legacy_seq ASC',
                    limit: 50);
                if (rows.isEmpty) break;
                cursor = ((rows.last['legacy_seq'] as num?) ?? 0).toInt();
              }
            }));
        // نفس العمل مقارنةً: استعلامان لكل دورة (N+1) مقابل قراءتين مجمّعتين.
        record(subs, txs, 'closed_debtors_naive', await _measure(() async {
          await ReadSession.run(db, (session) async {
            final periods = await const ClosedPeriodRepository().all(session);
            for (final period in periods) {
              await const ClosedPeriodRepository().debtors(session, period.id);
              await const ClosedPeriodRepository().uids(session, period.id);
            }
          });
        }, runs: 3));
        record(subs, txs, 'closed_debtors_batched', await _measure(() async {
          await ReadSession.run(db, (session) async {
            final periods = await const ClosedPeriodRepository().all(session);
            final debtors = await session.query('closed_period_debtors');
            final uids = await session.query('closed_period_uids');
            final byPeriod = <String, int>{};
            for (final d in debtors) {
              byPeriod['${d['period_id']}'] = (byPeriod['${d['period_id']}'] ?? 0) + 1;
            }
            for (final u in uids) {
              byPeriod['${u['period_id']}'] = (byPeriod['${u['period_id']}'] ?? 0) + 1;
            }
            expect(byPeriod.length, periods.length);
          });
        }, runs: 3));
        record(subs, txs, 'projection_full', await _measure(() async {
          final state =
              await ReadSession.run(db, const LegacyStateProjector().project);
          expect((state['closedPeriods'] as List).length, closedCount);
        }, runs: 3));
        record(subs, txs, 'startup_local_approx', await _measure(() async {
          final conn = await openDatabase(env.dbPath, singleInstance: false);
          try {
            await conn.query('subscribers', orderBy: 'legacy_seq ASC');
            await ReadSession.run(conn, const LegacyStateProjector().project);
          } finally {
            await conn.close();
          }
        }, runs: 3));
        record(subs, txs, 'month_summary_cold', await _measure(() async {
          await FinancialDashboard(db).monthSummary('2025-06');
        }, runs: 3));
        final dashboard = FinancialDashboard(db);
        await dashboard.monthSummary('2025-06');
        record(subs, txs, 'month_summary_warm', await _measure(() async {
          await dashboard.monthSummary('2025-06');
        }, runs: 10));
        record(
            subs,
            txs,
            'ont_history',
            await _measure(() async {
              await db.query('ont_readings',
                  where: 'subscriber_id = ?',
                  whereArgs: ['C000042'],
                  orderBy: 'read_at DESC',
                  limit: 100);
            }));
        record(
            subs,
            txs,
            'notifications_open',
            await _measure(() async {
              await db.query('notification_log',
                  where: "state = 'open'",
                  orderBy: 'at DESC',
                  limit: 50);
            }));
        record(
            subs,
            txs,
            'wa_queue_pending',
            await _measure(() async {
              await db.query('wa_outbox',
                  where: "status = 'queued'",
                  orderBy: 'created_at ASC',
                  limit: 100);
            }));

        // كتابة ذرّية صغيرة.
        var writeSeq = 0;
        record(
            subs,
            txs,
            'atomic_write_small',
            await _measure(() async {
              final key = 'bench-${writeSeq++}';
              await UnitOfWork(db).run((txn) async {
                await txn.insert('settings', {
                  'key': key,
                  'value_json': '1',
                  'updated_at': 'now',
                  'revision': 0,
                });
              });
            }, runs: 20));

        // حجم القاعدة وWAL.
        final dbSize = await File(env.dbPath).length();
        final walFile = File('${env.dbPath}-wal');
        final walSize = await walFile.exists() ? await walFile.length() : 0;
        await db.rawQuery('PRAGMA wal_checkpoint(TRUNCATE)');
        final walAfter =
            await walFile.exists() ? await walFile.length() : 0;
        // ignore: avoid_print
        print('M10|size=$subs/$txs|dbBytes=$dbSize|walBytes=$walSize'
            '|walAfterCheckpoint=$walAfter|rssBytes=${ProcessInfo.currentRss}');

        if (subs == 5000) {
          // نسخة واستعادة على الحجم المستهدف.
          final partial = await _measure(() async {
            final artifact = await DatabaseBackupService(
              db: db,
              passphrase: 'synthetic benchmark passphrase',
              context: const BackupContext(
                  agentId: 'agent-bench', deviceId: 'device-bench', appVersion: 'bench'),
            ).create();
            final staging = '${env.dir.path}${Platform.pathSeparator}stage.db';
            final service = RestoreService(
              targetPath: '${env.dir.path}${Platform.pathSeparator}unused.db',
              stagingPath: staging,
              currentAgentId: 'agent-bench',
            );
            await service.verify(
                envelopeJson: artifact.envelopeJson,
                passphrase: 'synthetic benchmark passphrase');
          }, runs: 3);
          record(subs, txs, 'backup_and_verify', partial);
        }
      } finally {
        await env.tearDown();
      }
    }
  }, timeout: const Timeout(Duration(minutes: 25)));

  test('R13: استيراد قديم كبير 5000 مشترك و100000 حركة', () async {
    final env = RelationalEnv();
    await env.setUp();
    try {
      await generateSyntheticDataset(env.db,
          subscribers: 5000, transactions: 100000);
      final state =
          await ReadSession.run(env.db, const LegacyStateProjector().project);
      final legacyPath =
          '${env.dir.path}${Platform.pathSeparator}legacy-large.db';
      final legacyDb = await databaseFactory.openDatabase(
        legacyPath,
        options: OpenDatabaseOptions(singleInstance: false),
      );
      await legacyDb.execute(
          'CREATE TABLE app_state (id TEXT PRIMARY KEY, json TEXT NOT NULL, updated_at TEXT NOT NULL)');
      await legacyDb.insert('app_state', {
        'id': 'app',
        'json': jsonEncode(state),
        'updated_at': 'now',
      });
      await legacyDb.close();

      final targetPath =
          '${env.dir.path}${Platform.pathSeparator}target-large.db';
      final target = await WakeelDatabase.open(path: targetPath);
      try {
        await MigrationRunner(db: target.db, migrations: kMigrations).run();
        final rssBefore = ProcessInfo.currentRss;
        final watch = Stopwatch()..start();
        final report = await LegacyImporter(
          source: LegacySource(legacyPath),
          target: target.db,
        ).run();
        watch.stop();
        final rssAfter = ProcessInfo.currentRss;
        // ignore: avoid_print
        print('R13|import_ms=${watch.elapsedMilliseconds}'
            '|rssBefore=$rssBefore|rssAfter=$rssAfter'
            '|customers=${report.writtenRows['customers']}'
            '|transactions=${report.writtenRows['transactions']}'
            '|portal=${report.writtenRows['portalHistory']}'
            '|closed=${report.writtenRows['closedPeriods']}');
        expect(report.completed, isTrue);
        expect(report.integrity, 'ok');
        expect((report.writtenRows['transactions'] ?? 0) +
            (report.writtenRows['portalHistory'] ?? 0), greaterThan(0));
      } finally {
        await target.close();
      }
    } finally {
      await env.tearDown();
    }
  }, timeout: const Timeout(Duration(minutes: 20)));

  test('M10: التنازع بين كاتب منفصل والقراءة', () async {
    final env = RelationalEnv();
    await env.setUp();
    addTearDown(env.tearDown);
    await generateSyntheticDataset(env.db,
        subscribers: 5000, transactions: 100000);

    final port = ReceivePort();
    addTearDown(port.close);
    final done = port.first;
    final watch = Stopwatch()..start();
    final isolate = await Isolate.spawn(
        _benchWriter, [port.sendPort, env.dbPath, 50]);
    addTearDown(isolate.kill);
    var reads = 0;
    while (true) {
      final finished = await Future.any([
        done.then((_) => true),
        Future.delayed(const Duration(milliseconds: 5), () => false),
      ]);
      await env.db.query('subscribers', limit: 50);
      reads++;
      if (finished) break;
    }
    watch.stop();
    // ignore: avoid_print
    print('M10|concurrency|reads=$reads|elapsedMs=${watch.elapsedMilliseconds}');
  }, timeout: const Timeout(Duration(minutes: 10)));

  tearDownAll(() {
    final dir = Directory('quality_reports');
    dir.createSync(recursive: true);
    File('${dir.path}${Platform.pathSeparator}m10_perf.json')
        .writeAsStringSync(const JsonEncoder.withIndent('  ').convert(report));
    // ignore: avoid_print
    print('M10-REPORT ${jsonEncode(report)}');
  });
}

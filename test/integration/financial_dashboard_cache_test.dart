// M11-R R14: ذاكرة اللوحة المالية محدودة وتُبطل عند كتابة مستقلة.
@Tags(['integration'])
library;

import 'dart:io';
import 'dart:isolate';

import 'package:flutter_test/flutter_test.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';
import 'package:wakeel_app/data/db/database.dart';
import 'package:wakeel_app/data/db/unit_of_work.dart';
import 'package:wakeel_app/data/finance/financial_dashboard.dart';

import '../support/financial_fixtures.dart';
import '../support/relational_env.dart';

Future<void> _insertTransaction(List<Object?> args) async {
  final path = args[0] as String;
  final out = args[1] as SendPort;
  final index = args[2] as int;
  sqfliteFfiInit();
  final db = await databaseFactoryFfi.openDatabase(
    path,
    options: OpenDatabaseOptions(
      singleInstance: false,
      onConfigure: WakeelDatabase.configure,
    ),
  );
  try {
    await db.insert('transactions', {
      'row_uid': 'external:$index',
      'legacy_seq': 999999 + index,
      'origin': 'new',
      'id': 'EXT-$index',
      'op_id': 'EXT-OP-$index',
      'kind': 'payment',
      'raw_type': 'income',
      'amount': 1234.0,
      'source': 'local',
      'raw_json': '{}',
      'created_at': 'now',
    });
    out.send('done');
  } finally {
    await db.close();
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  late RelationalEnv env;
  setUp(() async {
    env = RelationalEnv();
    await env.setUp();
    await env.seed(financialFixtures['local_ledger']!());
  });
  tearDown(() => env.tearDown());

  test('محرك واحد مُخزَّن، ويُعاد بناؤه بعد كاتب مستقل', () async {
    final dashboard = FinancialDashboard(env.db);
    final first = await dashboard.engine();
    final second = await dashboard.engine();
    expect(identical(first, second), isTrue, reason: 'لا تخزين');

    final port = ReceivePort();
    addTearDown(port.close);
    final done = port.first;
    await Isolate.spawn(_insertTransaction, [env.dbPath, port.sendPort, 1]);
    await done;

    final third = await dashboard.engine();
    expect(identical(second, third), isFalse, reason: 'لم تُبطل الذاكرة');
    expect(third.txs.length, second.txs.length + 1);
  });

  test('الملخص الدافئ لا يعيد بناء المحرك', () async {
    final dashboard = FinancialDashboard(env.db);
    await dashboard.monthSummary('2025-06');
    final engine = await dashboard.engine();
    for (var i = 0; i < 100; i++) {
      await dashboard.monthSummary('2025-0${(i % 9) + 1}');
    }
    expect(identical(engine, await dashboard.engine()), isTrue);
  });

  test('proxy طويل التشغيل: قراءات وكتابات وتحديثات متكررة بذاكرة محدودة',
      () async {
    final dashboard = FinancialDashboard(env.db);
    final before = ProcessInfo.currentRss;

    for (var i = 0; i < 300; i++) {
      final month = '2025-${((i % 12) + 1).toString().padLeft(2, '0')}';
      await dashboard.monthSummary(month);
    }
    final afterReads = ProcessInfo.currentRss;

    for (var i = 0; i < 100; i++) {
      await UnitOfWork(env.db).run((txn) async {
        await txn.insert('settings', {
          'key': 'mem-$i',
          'value_json': '1',
          'updated_at': 'now',
          'revision': 0,
        });
      });
    }
    final afterWrites = ProcessInfo.currentRss;

    // خمسة كتاب مستقلين متتالين: الكاش يجب أن يُبطل ويُعاد كل مرة.
    var lastEngine = await dashboard.engine();
    for (var i = 0; i < 5; i++) {
      final port = ReceivePort();
      final done = port.first;
      await Isolate.spawn(_insertTransaction, [env.dbPath, port.sendPort, 10 + i]);
      await done;
      port.close();
      final engine = await dashboard.engine();
      expect(identical(lastEngine, engine), isFalse,
          reason: 'لم يُبطل الكاش بعد كاتب مستقل $i');
      lastEngine = engine;
    }
    final afterAll = ProcessInfo.currentRss;

    // ignore: avoid_print
    print('MEM|before=$before|afterReads=$afterReads|'
        'afterWrites=$afterWrites|afterAll=$afterAll');
    expect(afterAll - before, lessThan(200 * 1024 * 1024));
    expect(afterWrites - afterReads, lessThan(100 * 1024 * 1024));
  });
}

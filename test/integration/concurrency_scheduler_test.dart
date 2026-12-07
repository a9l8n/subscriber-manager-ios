// M5: جدولة الاتصالات والمعاملات، القفل داخل نفس العزل، busy/backoff،
// عزلتان مستقلتان، تحديثات متزامنة، وضغط 100 عملية.
@Tags(['integration'])
library;

import 'dart:async';
import 'dart:isolate';

import 'package:flutter_test/flutter_test.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';
import 'package:wakeel_app/data/access/read_session.dart';
import 'package:wakeel_app/data/db/database.dart';
import 'package:wakeel_app/data/db/database_scheduler.dart';
import 'package:wakeel_app/data/db/unit_of_work.dart';
import 'package:wakeel_app/data/operations/financial_operation_service.dart';
import 'package:wakeel_app/data/write/subscriber_write_repository.dart';

import '../support/relational_env.dart';

/// يفتح اتصاله الخاص، يبدأ معاملة كتابة ويحتفظ بها حتى يصله 'release'.
Future<void> _lockHolder(List<Object?> args) async {
  final out = args[0] as SendPort;
  final path = args[1] as String;
  final inbox = ReceivePort();
  out.send(inbox.sendPort);
  final release = Completer<void>();
  inbox.listen((message) {
    if (message == 'release' && !release.isCompleted) release.complete();
  });
  sqfliteFfiInit();
  final db = await databaseFactoryFfi.openDatabase(
    path,
    options: OpenDatabaseOptions(
      singleInstance: false,
      onConfigure: WakeelDatabase.configure,
    ),
  );
  try {
    await UnitOfWork(db).run((txn) async {
      await txn.insert('settings',
          {'key': 'held', 'value_json': '1', 'updated_at': 'now'});
      out.send('holding');
      await release.future;
    });
    out.send('released');
  } finally {
    await db.close();
    inbox.close();
  }
}

/// كاتب في عزل مستقل تماماً.
Future<void> _writerIsolate(List<Object?> args) async {
  final out = args[0] as SendPort;
  final path = args[1] as String;
  final key = args[2] as String;
  sqfliteFfiInit();
  final db = await databaseFactoryFfi.openDatabase(
    path,
    options: OpenDatabaseOptions(
      singleInstance: false,
      onConfigure: WakeelDatabase.configure,
    ),
  );
  try {
    await UnitOfWork(db).run((txn) async {
      await txn.insert('settings',
          {'key': key, 'value_json': '1', 'updated_at': 'now'});
    });
    out.send('ok:$key');
  } catch (error) {
    out.send('err:$key:${error.runtimeType}');
  } finally {
    await db.close();
  }
}

class _Messages {
  _Messages(ReceivePort port) : _iterator = StreamIterator<dynamic>(port);
  final StreamIterator<dynamic> _iterator;
  Future<dynamic> next() async {
    await _iterator.moveNext();
    return _iterator.current;
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  late RelationalEnv env;
  setUp(() async {
    env = RelationalEnv();
    await env.setUp();
  });
  tearDown(() => env.tearDown());

  test('كاتبان في نفس العزل: المنتظر لا يمنع COMMIT النشط', () async {
    final second = await env.openIndependent();
    addTearDown(second.close);
    final uowA = UnitOfWork(env.db);
    final uowB = UnitOfWork(second);
    final gate = Completer<void>();

    final first = uowA.run((txn) async {
      await txn.insert('settings',
          {'key': 'a', 'value_json': '1', 'updated_at': 'now'});
      gate.complete();
      await Future<void>.delayed(const Duration(milliseconds: 300));
    });
    await gate.future;

    await uowB.run((txn) async {
      // وصل الكاتب الثاني بعد اكتمال الأول وCOMMIT.
      final rows = await txn.query('settings', where: 'key = ?', whereArgs: ['a']);
      expect(rows, hasLength(1), reason: 'بدأ الثاني قبل commit الأول');
      await txn.insert('settings',
          {'key': 'b', 'value_json': '1', 'updated_at': 'now'});
    });
    await first;
    expect(await env.db.query('settings'), hasLength(2));
  });

  test('منع التداخل: معاملة داخل معاملة على نفس الاتصال', () async {
    final uow = UnitOfWork(env.db);
    await expectLater(
      uow.run((txn) async {
        await uow.run((inner) async {});
      }),
      throwsA(isA<NestedDatabaseUseException>()),
    );
  });

  test('منع التداخل: معاملة داخل معاملة على اتصال آخر', () async {
    final second = await env.openIndependent();
    addTearDown(second.close);
    await expectLater(
      UnitOfWork(env.db).run((txn) async {
        await UnitOfWork(second).run((inner) async {});
      }),
      throwsA(isA<NestedDatabaseUseException>()),
    );
  });

  test('منع التداخل: جلسة قراءة داخل معاملة على نفس الاتصال', () async {
    await expectLater(
      UnitOfWork(env.db).run((txn) async {
        await ReadSession.run(env.db, (session) async {});
      }),
      throwsA(isA<NestedDatabaseUseException>()),
    );
  });

  test('كاتبان في عزلتين مستقلتين', () async {
    final port = ReceivePort();
    addTearDown(port.close);
    final messages = _Messages(port);
    final isolates = [
      await Isolate.spawn(_writerIsolate, [port.sendPort, env.dbPath, 'iso-a']),
      await Isolate.spawn(_writerIsolate, [port.sendPort, env.dbPath, 'iso-b']),
    ];
    addTearDown(() {
      for (final isolate in isolates) {
        isolate.kill();
      }
    });
    final results = [await messages.next(), await messages.next()];
    expect(results.where((r) => '$r'.startsWith('ok:')).length, 2,
        reason: '$results');
    final keys = {
      for (final row in await env.db.query('settings')) '${row['key']}'
    };
    expect(keys, containsAll(['iso-a', 'iso-b']));
  });

  test('SQLITE_BUSY: فشل ظاهر ثم إعادة محاولة محدودة تنجح', () async {
    final port = ReceivePort();
    addTearDown(port.close);
    final messages = _Messages(port);
    final holder =
        await Isolate.spawn(_lockHolder, [port.sendPort, env.dbPath]);
    addTearDown(holder.kill);
    final holderSend = await messages.next() as SendPort;
    expect(await messages.next(), 'holding');

    await env.db.rawQuery('PRAGMA busy_timeout = 200');
    await expectLater(
      UnitOfWork(env.db).run((txn) async {
        await txn.insert('settings',
            {'key': 'no-retry', 'value_json': '1', 'updated_at': 'now'});
      }),
      throwsA(predicate((e) => e is DatabaseException && UnitOfWork.isBusyError(e))),
    );

    final firstRetry = Completer<void>();
    var retries = 0;
    final retried = UnitOfWork(env.db).runLocal(
      (txn) async {
        await txn.insert('settings',
            {'key': 'after-retry', 'value_json': '1', 'updated_at': 'now'});
      },
      onBusyRetry: (attempt, error) {
        retries++;
        if (!firstRetry.isCompleted) firstRetry.complete();
      },
    );
    await firstRetry.future;
    holderSend.send('release');
    await retried;
    expect(retries, greaterThanOrEqualTo(1));
    expect(await messages.next(), 'released');
    expect(
        await env.db.query('settings',
            where: 'key = ?', whereArgs: ['after-retry']),
        hasLength(1));
    await env.db.rawQuery('PRAGMA busy_timeout = 5000');
  });

  test('تحديثات متزامنة: نفس المشترك تُرفض الثانية، ومشتركان مختلفان ينجحان',
      () async {
    await UnitOfWork(env.db).run((txn) async {
      await SubscriberWriteRepository(txn).insert(id: 'C1');
      await SubscriberWriteRepository(txn).insert(id: 'C2');
    });

    Future<String> attempt(String id, String name) async {
      try {
        await UnitOfWork(env.db).run((txn) async {
          await SubscriberWriteRepository(txn)
              .updateWithRevision(id, 0, {'name': name});
        });
        return 'ok';
      } catch (error) {
        return '${error.runtimeType}';
      }
    }

    final same = await Future.wait([attempt('C1', 'أ'), attempt('C1', 'ب')]);
    expect(same.where((r) => r == 'ok').length, 1, reason: '$same');
    expect(same.where((r) => r == 'StaleWriteException').length, 1,
        reason: '$same');

    final different = await Future.wait([
      attempt('C1', 'ج'), // revision صار 1، لكن المحاولة تقرأ 0
      attempt('C2', 'د'),
    ]);
    expect(different.where((r) => r == 'StaleWriteException').length, 1,
        reason: '$different');
    expect(different.where((r) => r == 'ok').length, 1, reason: '$different');
  });

  test('ضغط: 100 عملية مالية متزامنة بلا تكرار أو فقدان', () async {
    final service = FinancialOperationService(db: env.db);
    final results = await Future.wait([
      for (var i = 0; i < 100; i++)
        service.executeLocal(
          OperationRequest(
              opId: 'stress-$i',
              kind: 'payment',
              subjectId: 'S1',
              amount: (i + 1).toDouble()),
          (session) async {
            await session.ledger.insertEntry(
              rowUid: 'stress-$i:tx',
              opId: 'stress-$i',
              type: 'income',
              amount: (i + 1).toDouble(),
              subscriberId: 'S1',
            );
            return {'i': i};
          },
        )
    ]);
    expect(results, hasLength(100));
    final ops = await env.db.query('operations');
    final txs = await env.db.query('transactions');
    expect(ops, hasLength(100));
    expect(txs, hasLength(100));
    expect({for (final o in ops) '${o['op_id']}'}.length, 100);
    expect({for (final t in txs) '${t['op_id']}'}.length, 100);
  });
}

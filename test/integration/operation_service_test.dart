// M4: الكتابة الذرية، دورة حياة العمليات، منع التكرار، التعارض الدائم، النوايا.
@Tags(['integration'])
library;

import 'dart:async';
import 'dart:isolate';

import 'package:flutter_test/flutter_test.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';
import 'package:wakeel_app/data/db/database.dart';
import 'package:wakeel_app/data/db/unit_of_work.dart';
import 'package:wakeel_app/data/operations/financial_operation_service.dart';
import 'package:wakeel_app/data/write/financial_write_session.dart';
import 'package:wakeel_app/data/write/settings_write_repository.dart';
import 'package:wakeel_app/data/write/subscriber_write_repository.dart';
import 'package:wakeel_app/data/write/write_errors.dart';

import '../support/relational_env.dart';

class FakeGateway implements ExternalGateway {
  FakeGateway(this.handler);
  final Future<Map<String, dynamic>> Function(ExternalRequest) handler;
  int calls = 0;
  @override
  Future<Map<String, dynamic>> send(ExternalRequest request) {
    calls++;
    return handler(request);
  }
}

OperationRequest _payment(String opId, double amount, {String? card}) =>
    OperationRequest(
      opId: opId,
      kind: 'payment',
      subjectId: 'S1',
      amount: amount,
      payload: {
        'fundingAccount': 'cash',
        'occurredAt': '2026-01-10T10:00:00+03:00',
        if (card != null) 'cardNumber': card,
      },
    );

Future<Map<String, dynamic>> _applyPayment(
  FinancialWriteSession session, {
  required String opId,
  required double amount,
  String subscriberId = 'S1',
}) async {
  await session.ledger.insertEntry(
    rowUid: '$opId:tx',
    opId: opId,
    type: 'income',
    amount: amount,
    subscriberId: subscriberId,
    fundingAccount: 'cash',
  );
  return {'rowUid': '$opId:tx'};
}

/// عامل مطالبة في عزل مستقل (محاكاة محرك Flutter ثانٍ).
/// يفتح اتصاله الخاص، ينتظر إشارة البدء، ثم يحاول حجز نفس معرّف العملية.
Future<void> _claimWorker(List<Object?> args) async {
  final out = args[0] as SendPort;
  final path = args[1] as String;
  final opId = args[2] as String;
  final inbox = ReceivePort();
  out.send(['ready', inbox.sendPort]);
  final go = Completer<void>();
  inbox.listen((message) {
    if (message == 'go' && !go.isCompleted) go.complete();
  });
  await go.future;
  sqfliteFfiInit();
  final db = await databaseFactoryFfi.openDatabase(
    path,
    options: OpenDatabaseOptions(
      singleInstance: false,
      onConfigure: WakeelDatabase.configure,
    ),
  );
  try {
    final service = FinancialOperationService(db: db);
    final outcome = await service.executeLocal(
      _payment(opId, 600),
      (s) => _applyPayment(s, opId: opId, amount: 600),
    );
    out.send(['done', outcome.state.name, outcome.replayed]);
  } catch (error) {
    out.send(['error', '${error.runtimeType}']);
  } finally {
    await db.close();
    inbox.close();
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

  test('كتابة ذرية ناجحة: العملية والحركة والامتداد والأحداث', () async {
    final service = FinancialOperationService(db: env.db);
    final outcome = await service.executeLocal(
      _payment('op-1', 10000),
      (s) => _applyPayment(s, opId: 'op-1', amount: 10000),
    );
    expect(outcome.state, OperationState.committed);
    expect(outcome.result?['rowUid'], 'op-1:tx');

    final ops = await env.db.query('operations');
    expect(ops.single['status'], 'committed');
    expect(ops.single['intent_json'], isNotNull);
    expect(await env.db.query('transactions'), hasLength(1));
    expect(await env.db.query('payments'), hasLength(1));
    final events = await env.db.query('operation_events', orderBy: 'id ASC');
    expect(events.map((e) => e['event']), ['claimed', 'committed']);
  });

  test('فشل جزئي: تراجع كامل وحدث فشل دائم', () async {
    final service = FinancialOperationService(db: env.db);
    await expectLater(
      service.executeLocal(_payment('op-fail', 1000), (s) async {
        await _applyPayment(s, opId: 'op-fail', amount: 1000);
        throw StateError('boom');
      }),
      throwsStateError,
    );
    expect(await env.db.query('transactions'), isEmpty);
    expect(await env.db.query('payments'), isEmpty);
    expect(await env.db.query('operations'), isEmpty);
    final events = await env.db.query('operation_events');
    expect(events.map((e) => e['event']), contains('failed'));
  });

  test('إعادة نفس العملية: نفس النتيجة بلا أثر مالي ثانٍ', () async {
    final service = FinancialOperationService(db: env.db);
    var effects = 0;
    Future<OperationOutcome> run() => service.executeLocal(
          _payment('op-replay', 500),
          (s) async {
            effects++;
            return _applyPayment(s, opId: 'op-replay', amount: 500);
          },
        );
    final first = await run();
    final second = await run();
    expect(first.replayed, isFalse);
    expect(second.replayed, isTrue);
    expect(second.state, OperationState.committed);
    expect(effects, 1);
    expect(await env.db.query('transactions'), hasLength(1));
  });

  test('نفس المعرّف بحمولة مختلفة: رفض وتعارض دائم', () async {
    final service = FinancialOperationService(db: env.db);
    await service.executeLocal(
      _payment('op-conf', 1000),
      (s) => _applyPayment(s, opId: 'op-conf', amount: 1000),
    );
    await expectLater(
      service.executeLocal(
        _payment('op-conf', 2000),
        (s) => _applyPayment(s, opId: 'op-conf', amount: 2000),
      ),
      throwsA(isA<OperationPayloadConflict>()),
    );
    expect(await env.db.query('transactions'), hasLength(1));
    final conflicts = await env.db.query('operation_conflicts');
    expect(conflicts, hasLength(1));
    expect(conflicts.single['reason'], 'same_op_id_different_payload');
    expect(conflicts.single['op_id'], 'op-conf');
    expect(await env.db.query('operations'), hasLength(1));
  });

  test('تكرار تاريخي: معرّف موجود في سجل قديم لا يُنفَّذ مرة ثانية', () async {
    await env.db.insert('subscribers', {
      'id': 'S1',
      'legacy_seq': 0,
      'raw_json': '{}',
      'created_at': '',
      'updated_at': '',
    });
    await env.db.insert('transactions', {
      'row_uid': 'legacy:1',
      'legacy_seq': 1,
      'origin': 'legacy',
      'id': 'HIST',
      'op_id': 'HIST-1',
      'kind': 'payment',
      'raw_type': 'income',
      'amount': 7000.0,
      'source': 'local',
      'raw_json': '{"id":"HIST","opId":"HIST-1"}',
      'created_at': '',
    });

    final service = FinancialOperationService(db: env.db);
    await expectLater(
      service.executeLocal(
        _payment('HIST-1', 7000),
        (s) => _applyPayment(s, opId: 'HIST-1', amount: 7000),
      ),
      throwsA(isA<HistoricalOperationConflict>()),
    );
    expect(await env.db.query('transactions'), hasLength(1));
    expect(await env.db.query('operations'), isEmpty);
    final conflicts = await env.db.query('operation_conflicts');
    expect(conflicts.single['reason'], 'op_id_exists_in_legacy_records');
  });

  test('رصيد سابق غير مطابق: رفض بلا كتابة، ثم نجاح بالرصيد الصحيح', () async {
    await env.db.insert('subscribers', {
      'id': 'C1',
      'legacy_seq': 0,
      'opening_debt': 30000.0,
      'ledger_adjust': 0.0,
      'ledger_version': 1,
      'legacy_debt': 0.0,
      'raw_json': '{}',
      'created_at': '',
      'updated_at': '',
    });
    final service = FinancialOperationService(db: env.db);
    await expectLater(
      service.executeLocal(_payment('op-stale', 1000), (s) async {
        await s.requireCustomerBalance('C1', expected: 99999);
        return _applyPayment(s, opId: 'op-stale', amount: 1000, subscriberId: 'C1');
      }),
      throwsA(isA<StaleBalanceException>()),
    );
    expect(await env.db.query('transactions'), isEmpty);

    final ok = await service.executeLocal(_payment('op-stale', 1000), (s) async {
      await s.requireCustomerBalance('C1', expected: 30000);
      return _applyPayment(s, opId: 'op-stale', amount: 1000, subscriberId: 'C1');
    });
    expect(ok.state, OperationState.committed);
  });

  test('نية معلّقة تدوم بعد إعادة التشغيل ولا تُرسل تلقائياً', () async {
    final gateway = FakeGateway((_) async => {'ref': 'X'});
    final service = FinancialOperationService(db: env.db, gateway: gateway);
    final begun = await service.beginExternal(_payment('op-pending', 500));
    expect(begun.state, OperationState.pending);

    final restarted =
        FinancialOperationService(db: env.db, gateway: gateway);
    final pending = await restarted.pendingOperations();
    expect(pending.map((e) => e.opId), contains('op-pending'));
    expect(pending.single.intentJson, isNotNull);

    final again = await restarted.executeExternal(
      _payment('op-pending', 500),
      commit: (s) => _applyPayment(s, opId: 'op-pending', amount: 500),
    );
    expect(again.state, OperationState.pending);
    expect(gateway.calls, 0, reason: 'أُعيد إرسال نية معلّقة تلقائياً');

    await restarted.abandonPending('op-pending', reason: 'مراجعة يدوية');
    final ops = await env.db.query('operations');
    expect(ops.single['status'], 'needs_review');
  });

  test('نتيجة خارجية غامضة: needs_review بلا إعادة محاولة', () async {
    final gateway = FakeGateway((_) async => throw TimeoutException('no reply'));
    final service = FinancialOperationService(db: env.db, gateway: gateway);
    final first = await service.executeExternal(
      _payment('op-amb', 1000),
      commit: (s) => _applyPayment(s, opId: 'op-amb', amount: 1000),
    );
    expect(first.state, OperationState.needsReview);
    expect(gateway.calls, 1);
    expect(await env.db.query('transactions'), isEmpty);
    final ops = await env.db.query('operations');
    expect(ops.single['status'], 'needs_review');

    final second = await service.executeExternal(
      _payment('op-amb', 1000),
      commit: (s) => _applyPayment(s, opId: 'op-amb', amount: 1000),
    );
    expect(second.state, OperationState.needsReview);
    expect(gateway.calls, 1, reason: 'أُعيد إرسال عملية غامضة');
  });

  test('رفض خارجي مؤكد: failed ودون أثر مالي', () async {
    final gateway =
        FakeGateway((_) async => throw const ExternalRejected('rejected'));
    final service = FinancialOperationService(db: env.db, gateway: gateway);
    await expectLater(
      service.executeExternal(
        _payment('op-rej', 1000),
        commit: (s) => _applyPayment(s, opId: 'op-rej', amount: 1000),
      ),
      throwsA(isA<ExternalRejected>()),
    );
    expect(await env.db.query('transactions'), isEmpty);
    final ops = await env.db.query('operations');
    expect(ops.single['status'], 'failed');
  });

  test('نقر مزدوج: أثر واحد فقط', () async {
    final service = FinancialOperationService(db: env.db);
    var effects = 0;
    Future<OperationOutcome> run() => service.executeLocal(
          _payment('op-double', 800),
          (s) async {
            effects++;
            return _applyPayment(s, opId: 'op-double', amount: 800);
          },
        );
    final results = await Future.wait([run(), run()]);
    expect(effects, 1);
    expect(results.where((r) => r.replayed).length, 1);
    expect(await env.db.query('transactions'), hasLength(1));
  });

  test('مطالبات متزامنة من عزلتين مستقلتين', () async {
    // ملاحظة: اتصالان داخل نفس العزل يظهر فيهما قفل معروف (موثّق في PROGRESS)؛
    // النموذج الإنتاجي عزلتان، وهذا ما يُختبر هنا.
    final port = ReceivePort();
    addTearDown(port.close);
    final iterator = StreamIterator<List<dynamic>>(port.cast<List<dynamic>>());
    Future<List<dynamic>> next() async {
      await iterator.moveNext();
      return iterator.current;
    }

    final isolates = [
      await Isolate.spawn(_claimWorker, [port.sendPort, env.dbPath, 'op-iso']),
      await Isolate.spawn(_claimWorker, [port.sendPort, env.dbPath, 'op-iso']),
    ];
    addTearDown(() {
      for (final isolate in isolates) {
        isolate.kill();
      }
    });

    final ready = [await next(), await next()];
    for (final message in ready) {
      expect(message[0], 'ready');
      (message[1] as SendPort).send('go');
    }
    final done = [await next(), await next()];
    expect(done.where((d) => d[0] == 'done' && d[2] == false).length, 1,
        reason: '$done');
    expect(done.where((d) => d[2] == true).length, 1, reason: '$done');
    expect(await env.db.query('transactions'), hasLength(1));
  });

  test('الطلب الخارجي خارج المعاملة، والنية محفوظة ومنقّاة قبله', () async {
    var probeSucceeded = false;
    Map<String, Object?>? intentAtCall;
    final gateway = FakeGateway((request) async {
      try {
        await env.db.execute('BEGIN');
        await env.db.execute('ROLLBACK');
        probeSucceeded = true;
      } catch (_) {
        probeSucceeded = false;
      }
      final probe = await env.openIndependent();
      final rows = await probe.query('operations',
          where: 'op_id = ?', whereArgs: [request.opId], limit: 1);
      intentAtCall = rows.isEmpty ? null : rows.first;
      await probe.close();
      expect(request.payload.containsKey('cardNumber'), isFalse);
      return {'ref': 'EXT-1'};
    });
    final service = FinancialOperationService(db: env.db, gateway: gateway);
    final outcome = await service.executeExternal(
      _payment('op-ext', 1000, card: 'SYNTHETIC-CARD'),
      commit: (s) => _applyPayment(s, opId: 'op-ext', amount: 1000),
    );
    expect(outcome.state, OperationState.committed);
    expect(probeSucceeded, isTrue, reason: 'نُفّذ طلب خارجي داخل معاملة');
    expect(intentAtCall?['status'], 'pending');
    expect('${intentAtCall?['intent_json']}', isNot(contains('SYNTHETIC-CARD')));
    expect(gateway.calls, 1);
  });

  test('كتابة من لقطة قديمة تُرفض بقفل الإصدار', () async {
    await UnitOfWork(env.db).run((txn) async {
      await SettingsWriteRepository(txn)
          .put('themeMode', 'light', expectedRevision: 0);
    });
    await expectLater(
      UnitOfWork(env.db).run((txn) async {
        await SettingsWriteRepository(txn)
            .put('themeMode', 'dark', expectedRevision: 0);
      }),
      throwsA(isA<StaleWriteException>()),
    );
    final rows = await env.db.query('settings');
    expect(rows.single['revision'], 1);
  });

  test('تحديث المشترك من لقطة قديمة يُرفض', () async {
    await UnitOfWork(env.db).run((txn) async {
      await SubscriberWriteRepository(txn).insert(id: 'C1', name: 'قديم');
    });
    await UnitOfWork(env.db).run((txn) async {
      await SubscriberWriteRepository(txn)
          .updateWithRevision('C1', 0, {'name': 'جديد'});
    });
    await expectLater(
      UnitOfWork(env.db).run((txn) async {
        await SubscriberWriteRepository(txn)
            .updateWithRevision('C1', 0, {'name': 'أقدم'});
      }),
      throwsA(isA<StaleWriteException>()),
    );
    final rows = await env.db.query('subscribers');
    expect(rows.single['name'], 'جديد');
    expect(rows.single['revision'], 1);
  });
}

// M5: حل المراجعة اليدوية، التكرار الدلالي، التخزين المعطوب، دوام النوايا.
@Tags(['integration'])
library;

import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:wakeel_app/data/operations/financial_operation_service.dart';
import 'package:wakeel_app/data/write/financial_write_session.dart';

import '../support/operation_fixtures.dart';
import '../support/relational_env.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  late RelationalEnv env;
  setUp(() async {
    env = RelationalEnv();
    await env.setUp();
  });
  tearDown(() => env.tearDown());

  OperationRequest payment(String opId, {String? businessKey}) =>
      paymentRequest(opId, 1000, businessKey: businessKey);

  Future<Map<String, dynamic>> commitPayment(
          FinancialWriteSession session, String opId) =>
      applyPayment(session, opId: opId, amount: 1000);

  Future<String> needsReview(String opId) async {
    final service = FinancialOperationService(db: env.db);
    final begun = await service.beginExternal(payment(opId));
    expect(begun.state, OperationState.pending);
    await service.abandonPending(opId, reason: 'مراجعة تجريبية');
    return opId;
  }

  test('resolveReview: تثبيت ثم رفض الحل المتكرر', () async {
    final opId = await needsReview('op-review');
    final service = FinancialOperationService(db: env.db);
    final resolved = await service.resolveReview(
      opId,
      executed: true,
      commit: (session) => commitPayment(session, opId),
    );
    expect(resolved.state, OperationState.committed);
    expect(await env.db.query('transactions'), hasLength(1));

    await expectLater(
      service.resolveReview(opId, executed: false),
      throwsStateError,
    );
    expect(await env.db.query('transactions'), hasLength(1));
  });

  test('resolveReview: قراران متعارضان متزامنان — فائز واحد متسق', () async {
    final opId = await needsReview('op-review-race');
    final second = await env.openIndependent();
    addTearDown(second.close);
    final a = FinancialOperationService(db: env.db);
    final b = FinancialOperationService(db: second);

    Future<String> resolve(FinancialOperationService s, bool executed) async {
      try {
        await s.resolveReview(
          opId,
          executed: executed,
          commit: executed ? (w) => commitPayment(w, opId) : null,
        );
        return 'ok';
      } catch (error) {
        return '${error.runtimeType}';
      }
    }

    final outcomes = await Future.wait([resolve(a, true), resolve(b, false)]);
    expect(outcomes.where((o) => o == 'ok').length, 1, reason: '$outcomes');
    final operation = (await env.db.query('operations',
            where: 'op_id = ?', whereArgs: [opId]))
        .single;
    final tx = await env.db.query('transactions');
    if (operation['status'] == 'committed') {
      expect(tx, hasLength(1));
    } else {
      expect(operation['status'], 'failed');
      expect(tx, isEmpty);
    }
  });

  test('resolveReview: قراران متطابقان متزامنان — أثر واحد', () async {
    final opId = await needsReview('op-review-same');
    final second = await env.openIndependent();
    addTearDown(second.close);
    final a = FinancialOperationService(db: env.db);
    final b = FinancialOperationService(db: second);

    Future<String> resolve(FinancialOperationService s) async {
      try {
        await s.resolveReview(opId,
            executed: true, commit: (w) => commitPayment(w, opId));
        return 'ok';
      } catch (error) {
        return '${error.runtimeType}';
      }
    }

    final outcomes = await Future.wait([resolve(a), resolve(b)]);
    expect(outcomes.where((o) => o == 'ok').length, 1, reason: '$outcomes');
    expect(await env.db.query('transactions'), hasLength(1));
  });

  test('مفتاح العملية التجارية: نفس العملية بمعرّفين تُرفض', () async {
    final service = FinancialOperationService(db: env.db);
    await service.executeLocal(
      payment('op-a', businessKey: 'ext:S1:event-1'),
      (s) => commitPayment(s, 'op-a'),
    );
    await expectLater(
      service.executeLocal(
        payment('op-b', businessKey: 'ext:S1:event-1'),
        (s) => commitPayment(s, 'op-b'),
      ),
      throwsA(isA<SemanticDuplicateException>()),
    );
    expect(await env.db.query('transactions'), hasLength(1));
    final conflict = (await env.db.query('operation_conflicts')).single;
    expect(conflict['reason'], 'semantic_duplicate_business_key');
    expect(conflict['op_id'], 'op-b');
  });

  test('دفعتان مشروعتان بنفس المبلغ بلا مفتاح تجاري تُقبلان', () async {
    final service = FinancialOperationService(db: env.db);
    await service.executeLocal(
        payment('op-p1'), (s) => commitPayment(s, 'op-p1'));
    await service.executeLocal(
        payment('op-p2'), (s) => commitPayment(s, 'op-p2'));
    expect(await env.db.query('transactions'), hasLength(2));
  });

  test('كشف المرشح المكرر دلالياً تحذير فقط لا يمنع', () async {
    final service = FinancialOperationService(db: env.db);
    await service.executeLocal(
        payment('op-first'), (s) => commitPayment(s, 'op-first'));
    final candidates =
        await service.potentialDuplicateOperationIds(payment('op-second'));
    expect(candidates, contains('op-first'));

    // لا يُرفض بسبب مجرد التشابه.
    await service.executeLocal(
        payment('op-second'), (s) => commitPayment(s, 'op-second'));
    expect(await env.db.query('transactions'), hasLength(2));
  });

  test('فشل التدقيق الدائم ظاهر ولا يمرّ كنجاح', () async {
    await env.db.execute('''
      CREATE TRIGGER audit_block BEFORE INSERT ON operation_events
      BEGIN SELECT RAISE(ABORT, 'audit down'); END
    ''');
    final service = FinancialOperationService(db: env.db);
    await expectLater(
      service.executeLocal(
          payment('op-audit'), (s) => commitPayment(s, 'op-audit')),
      throwsA(isA<DegradedStorageException>()),
    );
    expect(service.degraded, isTrue);
    expect(await env.db.query('transactions'), isEmpty);
    expect(await env.db.query('operations'), isEmpty);

    await env.db.execute('DROP TRIGGER audit_block');
    // fail-closed: نفس الخدمة تبقى رافضة حتى يُعاد إنشاؤها.
    await expectLater(
      service.executeLocal(
          payment('op-audit-2'), (s) => commitPayment(s, 'op-audit-2')),
      throwsA(isA<DegradedStorageException>()),
    );
    final fresh = FinancialOperationService(db: env.db);
    final outcome = await fresh.executeLocal(
        payment('op-audit-3'), (s) => commitPayment(s, 'op-audit-3'));
    expect(outcome.state, OperationState.committed);
  });

  test('نية دائمة تبقى بعد «إنهاء العملية» ولا تُرسل تلقائياً', () async {
    final gateway = FakeGateway((_) async => {'ref': 'X'});
    final before = FinancialOperationService(db: env.db, gateway: gateway);
    await before.beginExternal(payment('op-durable'));

    // محاكاة إنهاء العملية: لا شيء من كائن الخدمة السابق يُستعمل.
    final after = FinancialOperationService(db: env.db, gateway: gateway);
    final pending = await after.pendingOperations();
    expect(pending.map((e) => e.opId), contains('op-durable'));
    final outcome = await after.executeExternal(
      payment('op-durable'),
      commit: (s) => commitPayment(s, 'op-durable'),
    );
    expect(outcome.state, OperationState.pending);
    expect(gateway.calls, 0);
  });

  test('لا طلب خارجي مكرر عند إرسالين متزامنين', () async {
    final gateway = FakeGateway((_) async {
      await Future<void>.delayed(const Duration(milliseconds: 100));
      return {'ref': 'EXT'};
    });
    final service = FinancialOperationService(db: env.db, gateway: gateway);
    final results = await Future.wait([
      service.executeExternal(payment('op-ext-dup'),
          commit: (s) => commitPayment(s, 'op-ext-dup')),
      service.executeExternal(payment('op-ext-dup'),
          commit: (s) => commitPayment(s, 'op-ext-dup')),
    ]);
    expect(gateway.calls, 1);
    expect(results.where((r) => r.state == OperationState.committed).length, 1);
    expect(await env.db.query('transactions'), hasLength(1));
  });
}

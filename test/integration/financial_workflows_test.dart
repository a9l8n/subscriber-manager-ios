// M6: تكامل المجالات المالية في الكتابة العلائقية ومقارنتها بالمحرك القديم
// بعد كل عملية، إضافة إلى تسلسل عشوائي حتمي 1000 عملية.
@Tags(['integration'])
library;

import 'dart:math';

import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:wakeel_app/data/adapters/legacy_state_projector.dart';
import 'package:wakeel_app/data/db/unit_of_work.dart';
import 'package:wakeel_app/data/operations/financial_operation_service.dart';
import 'package:wakeel_app/data/operations/financial_workflow_service.dart';
import 'package:wakeel_app/data/write/financial_write_session.dart';
import 'package:wakeel_app/services/app_state.dart';
import 'package:wakeel_app/services/finance/finance_engine.dart';
import 'package:wakeel_app/services/finance/finance_time.dart';
import 'package:wakeel_app/services/ftth_api.dart';

import '../support/financial_fingerprint.dart';
import '../support/financial_fixtures.dart';
import '../support/relational_env.dart';

int _dbSeq = 0;

Future<AppState> _newApp() async {
  final app = AppState.forTest(
    api: FtthApi(client: MockClient((_) async => http.Response('{}', 404))),
    dbName: 'm6_app_${DateTime.now().microsecondsSinceEpoch}_${_dbSeq++}.db',
  );
  app.notifier = (id, title, body, {String payload = ''}) async {};
  await app.loadLocal();
  return app;
}

Future<AppState> _legacyWith(Map<String, dynamic> fixture) async {
  final app = await _newApp();
  await app.importBackup(fixture, merge: false);
  return app;
}

Set<String> _txIds(AppState app) => {for (final t in app.transactions) '${t['id']}'};

List<Map<String, dynamic>> _newTx(AppState app, Set<String> before) => [
      for (final t in app.transactions)
        if (!before.contains('${t['id']}')) t
    ];

Future<AppState> _projected(RelationalEnv env) async {
  final projected = await env.read(const LegacyStateProjector().project);
  final app = await _newApp();
  await app.importBackup(projected, merge: false);
  return app;
}

void _expectEquivalent(AppState legacy, AppState restored, String label) {
  final diff = financialDiff(
    captureFinancialFingerprint(legacy),
    captureFinancialFingerprint(restored),
  );
  expect(diff, isEmpty,
      reason: 'اختلاف مالي في $label:\n${diff.take(40).join('\n')}');
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  late RelationalEnv env;
  setUp(() async {
    env = RelationalEnv();
    await env.setUp();
  });
  tearDown(() => env.tearDown());

  test('تسديد كامل وجزئي + شرط الدين السابق', () async {
    final legacy = await _legacyWith(financialFixtures['local_ledger']!());
    await env.seed(legacy.exportBackup());
    final workflow = FinancialWorkflowService(db: env.db);

    var before = _txIds(legacy);
    await legacy.addPayment('S1', 10000, opId: 'm6-pay-1', note: 'تسديد');
    final first = _newTx(legacy, before).single;
    await workflow.recordPayment(
      opId: 'm6-pay-1',
      subscriberId: 'S1',
      amount: 10000,
      note: 'تسديد',
      occurredAt: DateTime.parse('${first['createdAt']}'),
    );
    _expectEquivalent(legacy, await _projected(env), 'تسديد كامل');

    before = _txIds(legacy);
    final expectedDebt = legacy.debtFor('S1');
    await legacy.addPayment('S1', 2500,
        opId: 'm6-pay-2', expectedDebt: expectedDebt, note: 'تسديد جزئي');
    final second = _newTx(legacy, before).single;
    await workflow.recordPayment(
      opId: 'm6-pay-2',
      subscriberId: 'S1',
      amount: 2500,
      expectedDebt: expectedDebt,
      note: 'تسديد جزئي',
      occurredAt: DateTime.parse('${second['createdAt']}'),
    );
    _expectEquivalent(legacy, await _projected(env), 'تسديد جزئي');
  });

  test('إضافة دين', () async {
    final legacy = await _legacyWith(financialFixtures['local_ledger']!());
    await env.seed(legacy.exportBackup());
    final workflow = FinancialWorkflowService(db: env.db);

    final before = _txIds(legacy);
    await legacy.addDebtOp('S1', 500, opId: 'm6-chg-1', note: 'دين جديد');
    final created = _newTx(legacy, before).single;
    await workflow.recordCharge(
      opId: 'm6-chg-1',
      subscriberId: 'S1',
      amount: 500,
      note: 'دين جديد',
      occurredAt: DateTime.parse('${created['createdAt']}'),
    );
    _expectEquivalent(legacy, await _projected(env), 'إضافة دين');
  });

  test('مصروف تشغيلي وتعبئة رصيد البوابة (ليست مصروف تشغيل)', () async {
    final legacy = await _legacyWith(financialFixtures['local_ledger']!());
    await env.seed(legacy.exportBackup());
    final workflow = FinancialWorkflowService(db: env.db);
    final wall = DateTime.utc(2026, 2, 5, 9, 30);

    var before = _txIds(legacy);
    await legacy.addExpense(
        category: 'نقل', amount: 500, opId: 'm6-exp-1', recordedWall: wall);
    var created = _newTx(legacy, before).single;
    await workflow.recordExpense(
      opId: 'm6-exp-1',
      amount: 500,
      category: 'نقل',
      occurredAt: DateTime.parse('${created['createdAt']}'),
    );
    _expectEquivalent(legacy, await _projected(env), 'مصروف');

    before = _txIds(legacy);
    await legacy.addExpense(
        category: 'شراء الرصيد',
        amount: 5000,
        fundingAccount: FinanceAccount.card,
        opId: 'm6-fund-1',
        recordedWall: wall);
    created = _newTx(legacy, before).single;
    await workflow.recordExpense(
      opId: 'm6-fund-1',
      amount: 5000,
      category: 'شراء الرصيد',
      fundingAccount: 'card',
      occurredAt: DateTime.parse('${created['createdAt']}'),
    );
    final check = await _projected(env);
    _expectEquivalent(legacy, check, 'تعبئة رصيد');
    final summary = check.finance.summarize(
        FinRange.monthOf('2026-02'));
    expect(summary.portalFunding, 5000);
    expect(summary.expenses, 500,
        reason: 'تعبئة الرصيد حُسبت مصروفاً تشغيلياً');
  });

  test('راجع الشركة', () async {
    final legacy = await _legacyWith(financialFixtures['local_ledger']!());
    await env.seed(legacy.exportBackup());
    final workflow = FinancialWorkflowService(db: env.db);
    final wall = DateTime.utc(2026, 1, 20, 12);

    final before = _txIds(legacy);
    await legacy.addRebate(
        amount: 10000, forMonth: '2026-01', opId: 'm6-reb-1', recordedWall: wall);
    final created = _newTx(legacy, before).single;
    await workflow.recordRebate(
      opId: 'm6-reb-1',
      amount: 10000,
      forMonth: '2026-01',
      occurredAt: DateTime.parse('${created['createdAt']}'),
    );
    _expectEquivalent(legacy, await _projected(env), 'راجع');
  });

  test('دفتر المالك وتسديد حسابه', () async {
    final legacy = await _legacyWith(financialFixtures['owner_and_intents']!());
    await env.seed(legacy.exportBackup());
    final workflow = FinancialWorkflowService(db: env.db);

    await legacy.addOwnerEntry(
        kind: 'capitalIn',
        amount: 5000,
        date: '2026-01-15',
        opId: 'm6-own-1');
    await workflow.recordOwnerEntry(
      opId: 'm6-own-1',
      kind: 'capitalIn',
      amount: 5000,
      date: '2026-01-15',
    );
    _expectEquivalent(legacy, await _projected(env), 'حركة مالك');

    await legacy.payOwnerAccount(
        amount: 10000, opId: 'm6-set-1', note: 'تسديد جزئي لحساب المالك');
    await workflow.settleOwner(
        opId: 'm6-set-1', amount: 10000, note: 'تسديد جزئي لحساب المالك');
    _expectEquivalent(legacy, await _projected(env), 'تسديد مالك');
  });

  test('تفعيل مدفوع وتفعيل بدين', () async {
    final legacy = await _legacyWith(financialFixtures['local_ledger']!());
    await env.seed(legacy.exportBackup());
    final workflow = FinancialWorkflowService(db: env.db);

    var before = _txIds(legacy);
    await legacy.recordActivationCharge(
      'S1',
      25000,
      username: 'sub1',
      chargeNote: 'تفعيل',
      paid: true,
      portalCost: 18000,
      opId: 'm6-act-1',
    );
    var created = _newTx(legacy, before).first;
    await workflow.recordActivation(
      opId: 'm6-act-1',
      subscriptionId: 'S1',
      amount: 25000,
      paid: true,
      portalCost: 18000,
      chargeNote: 'تفعيل',
      username: 'sub1',
      occurredAt: DateTime.parse('${created['createdAt']}'),
    );
    _expectEquivalent(legacy, await _projected(env), 'تفعيل مدفوع');

    before = _txIds(legacy);
    await legacy.recordActivationCharge(
      'S1',
      30000,
      username: 'sub1',
      chargeNote: 'تفعيل بالدين',
      paid: false,
      opId: 'm6-act-2',
    );
    created = _newTx(legacy, before).first;
    await workflow.recordActivation(
      opId: 'm6-act-2',
      subscriptionId: 'S1',
      amount: 30000,
      paid: false,
      chargeNote: 'تفعيل بالدين',
      username: 'sub1',
      occurredAt: DateTime.parse('${created['createdAt']}'),
    );
    _expectEquivalent(legacy, await _projected(env), 'تفعيل بدين');
  });

  test('تحصيل الدين المؤرشف لا يُحتسب إيراداً جديداً', () async {
    final legacy = await _legacyWith(financialFixtures['local_ledger']!());
    await env.seed(legacy.exportBackup());
    final workflow = FinancialWorkflowService(db: env.db);
    final beforeNet = legacy.finance
        .summarize(FinRange.monthOf('2026-02'))
        .subscriptionNetFlow;

    await workflow.collectArchivedDebt(
      opId: 'm6-arc-1',
      subscriberId: 'C1',
      amount: 4000,
      archiveCycleId: 'cycle-2026-01-01',
      occurredAt: DateTime.utc(2026, 2, 5, 9, 30),
    );
    final restored = await _projected(env);
    final summary = restored.finance.summarize(FinRange.monthOf('2026-02'));
    expect(summary.archivedDebtCollected, 4000);
    expect(summary.previousDebtCollected, greaterThanOrEqualTo(4000));
    expect(summary.subscriptionNetFlow, beforeNet,
        reason: 'تحصيل الدين السابق غيّر إيراد الاشتراكات');
  });

  test('عكس عملية: لا حذف، تدقيق دائم، والمحرك يستبعد الأصل', () async {
    final legacy = await _legacyWith(financialFixtures['local_ledger']!());
    await env.seed(legacy.exportBackup());
    final workflow = FinancialWorkflowService(db: env.db);

    final before = _txIds(legacy);
    await legacy.addPayment('S1', 10000, opId: 'm6-rev-base', note: 'دفعة');
    final created = _newTx(legacy, before).single;
    await workflow.recordPayment(
      opId: 'm6-rev-base',
      subscriberId: 'S1',
      amount: 10000,
      occurredAt: DateTime.parse('${created['createdAt']}'),
    );
    final afterPayment = await _projected(env);
    final debtAfterPayment = afterPayment.debtFor('S1');
    final revenueAfterPayment =
        afterPayment.finance.summarize(FinRange.all).accrualRevenue;

    final original = (await env.db.query('transactions',
            where: 'op_id = ?', whereArgs: ['m6-rev-base']))
        .single;
    final rowUid = '${original['row_uid']}';
    await workflow.reverseOperation(
        opId: 'm6-rev-1', targetRowUid: rowUid, reason: 'تصحيح تجريبي');
    final restored = await _projected(env);

    // الأصل موجود ولم يُعدَّل، وأُضيف قيد تعويضي تدقيقي.
    final after = (await env.db.query('transactions',
            where: 'row_uid = ?', whereArgs: [rowUid]))
        .single;
    expect(after['raw_json'], original['raw_json']);
    expect(restored.debtFor('S1'), greaterThan(debtAfterPayment));
    expect(restored.finance.summarize(FinRange.all).accrualRevenue,
        closeTo(revenueAfterPayment, 0.0001),
        reason: 'العكس غيّر الإيراد المحاسبي');
    expect(await env.db.query('audit_corrections'), hasLength(1));
    final compensation = (await env.db.query('transactions',
            where: 'op_id = ?', whereArgs: ['m6-rev-1']))
        .single;
    expect('${compensation['raw_type']}', 'charge');
    expect('${compensation['description']}', contains('تعديل الدين'));

    // إعادة نفس عملية العكس لا تكرر شيئاً.
    final replay = await workflow.reverseOperation(
        opId: 'm6-rev-1', targetRowUid: rowUid, reason: 'تصحيح تجريبي');
    expect(replay.replayed, isTrue);
    expect(await env.db.query('audit_corrections'), hasLength(1));
    expect(
        await env.db.query('transactions',
            where: 'op_id = ?', whereArgs: ['m6-rev-1']),
        hasLength(1));
  });

  test('إقفال دورة: سجل غير قابل للتعديل وبمعرّف فريد', () async {
    final envReady = await _newApp();
    await envReady.importBackup(financialFixtures['local_ledger']!(),
        merge: false);
    await env.seed(envReady.exportBackup());
    final workflow = FinancialWorkflowService(db: env.db);

    final input = ClosedPeriodInput(
      id: 'cycle-m6-1',
      opId: 'm6-close-1',
      month: '2026-02',
      cycleFrom: DateTime.utc(2026, 1, 1),
      cycleTo: DateTime.utc(2026, 2, 1),
      summary: {'collected': 10000, 'expenses': 500, 'debtTotal': 15000},
      debtors: [(id: 'S1', name: 'مشترك تجريبي 1', debt: 15000)],
      uids: {'op-1', 'op-2'},
      ownerDue: 5000,
      ownerPaid: 4000,
      note: 'إقفال M6',
    );
    final outcome = await workflow.recordClosedPeriod(input);
    expect(outcome.state, OperationState.committed);
    expect(await env.db.query('closed_periods'), hasLength(1));
    expect(await env.db.query('closed_period_debtors'), hasLength(1));
    expect(await env.db.query('closed_period_uids'), hasLength(2));

    await expectLater(
      workflow.recordClosedPeriod(ClosedPeriodInput(
        id: 'cycle-m6-1',
        opId: 'm6-close-2',
        month: '2026-02',
        cycleFrom: DateTime.utc(2026, 1, 1),
        cycleTo: DateTime.utc(2026, 2, 1),
        summary: const {},
      )),
      throwsStateError,
    );
    expect(await env.db.query('closed_periods'), hasLength(1));
  });

  test('تسلسل عشوائي حتمي: 1000 عملية مع مطابقة الأرصدة', () async {
    final legacy = await _legacyWith(financialFixtures['local_ledger']!());
    await env.seed(legacy.exportBackup());
    final workflow = FinancialWorkflowService(db: env.db);
    final random = Random(42);

    final initial = await UnitOfWork(env.db).run((txn) async {
      final session = FinancialWriteSession(txn);
      return {
        for (final id in ['C1', 'C2', 'C3']) id: await session.customerBalance(id)
      };
    });
    final expected = Map<String, double>.from(initial);
    final generated =
        <({String opId, int kind, String customer, double amount, DateTime at})>[];

    for (var i = 0; i < 1000; i++) {
      final opId = 'rnd-$i';
      final customer = ['C1', 'C2', 'C3'][random.nextInt(3)];
      final amount = (random.nextInt(50) + 1) * 100.0;
      final at = DateTime.utc(2026, 3, 1).add(Duration(minutes: i));
      final kind = random.nextInt(4);
      generated.add(
          (opId: opId, kind: kind, customer: customer, amount: amount, at: at));
      switch (kind) {
        case 0:
          await workflow.recordPayment(
              opId: opId,
              subscriberId: customer,
              amount: amount,
              occurredAt: at);
          expected[customer] = expected[customer]! - amount;
          break;
        case 1:
          await workflow.recordCharge(
              opId: opId,
              subscriberId: customer,
              amount: amount,
              occurredAt: at);
          expected[customer] = expected[customer]! + amount;
          break;
        case 2:
          await workflow.recordExpense(
              opId: opId,
              amount: amount,
              category: 'نقل',
              occurredAt: at);
          break;
        default:
          await workflow.recordRebate(
              opId: opId,
              amount: amount,
              forMonth: '2026-03',
              occurredAt: at);
      }
    }

    final actual = await UnitOfWork(env.db).run((txn) async {
      final session = FinancialWriteSession(txn);
      return {
        for (final id in ['C1', 'C2', 'C3']) id: await session.customerBalance(id)
      };
    });
    for (final id in expected.keys) {
      expect(actual[id], closeTo(expected[id]!, 0.0001), reason: id);
    }
    expect(await env.db.query('operations'), hasLength(1000));
    expect(await env.db.query('transactions'), hasLength(1005));
    expect(
        {for (final o in await env.db.query('operations')) '${o['op_id']}'}.length,
        1000);

    // إعادة عينة بنفس الحمولة: لا أثر جديد.
    final sample = generated.firstWhere((g) => g.kind == 0);
    final replay = await workflow.recordPayment(
        opId: sample.opId,
        subscriberId: sample.customer,
        amount: sample.amount,
        occurredAt: sample.at);
    expect(replay.replayed, isTrue);
    expect(await env.db.query('operations'), hasLength(1000));

    final restored = await _projected(env);
    expect(restored.finance.reconciliation()['duplicates'], isEmpty);
    // totalDebt يقصّ كل رصيد عند صفر (الرصيد الدائن لا يُخصم من ديون الآخرين).
    expect(
        restored.totalDebt,
        closeTo(
            actual.values.fold<double>(
                0, (sum, balance) => sum + (balance > 0 ? balance : 0)),
            0.0001));
  });
}

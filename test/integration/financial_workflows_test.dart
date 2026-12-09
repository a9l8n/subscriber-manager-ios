// M6: تكامل المجالات المالية في الكتابة العلائقية ومقارنتها بالمحرك القديم
// بعد كل عملية، إضافة إلى تسلسل عشوائي حتمي 1000 عملية.
@Tags(['integration'])
library;

import 'dart:convert';
import 'dart:math';

import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:wakeel_app/data/adapters/legacy_state_projector.dart';
import 'package:wakeel_app/data/db/unit_of_work.dart';
import 'package:wakeel_app/data/finance/financial_dashboard.dart';
import 'package:wakeel_app/data/operations/financial_operation_service.dart';
import 'package:wakeel_app/data/operations/financial_workflow_service.dart';
import 'package:wakeel_app/data/write/financial_write_session.dart';
import 'package:wakeel_app/data/write/write_errors.dart';
import 'package:wakeel_app/services/app_state.dart';
import 'package:wakeel_app/services/finance/audit_corrections.dart';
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

  // مطابقة النقد والرصيد الإلكتروني عبر كل المسارات، لا حركات المالك فقط.
  final a = legacy.finance.summarize(FinRange.all);
  final b = restored.finance.summarize(FinRange.all);
  expect(b.cashBoxFlow, closeTo(a.cashBoxFlow, 0.0001), reason: '$label: cashBoxFlow');
  expect(b.netCashFlow, closeTo(a.netCashFlow, 0.0001), reason: '$label: netCashFlow');
  expect(b.fundingByAccount, equals(a.fundingByAccount), reason: '$label: fundingByAccount');
  expect(b.workCashAdjustment, closeTo(a.workCashAdjustment, 0.0001));
  expect(b.workLiquidAdjustment, closeTo(a.workLiquidAdjustment, 0.0001));
}

Map<String, dynamic> _archiveFixture() => {
      'version': 1,
      'customers': [
        {
          'id': 'C1',
          'portalSubscriptionId': 'S1',
          'username': 'sub1',
          'name': 'مشترك تجريبي',
          'phone': '0000000001',
          'openingDebt': 30000,
          'ledgerAdjust': 0,
          'ledgerV': 1,
          'debt': 0,
        }
      ],
      'transactions': <Object>[],
      'closedPeriods': [
        {
          'id': 'cycle-arc-1',
          'opId': 'cycle-op-arc',
          'month': '2026-01',
          'cycleFrom': '2026-01-01T00:00:00.000Z',
          'cycleTo': '2026-02-01T00:00:00.000Z',
          'closedAt': '2026-02-01T00:00:01.000Z',
          'collected': 0,
          'expenses': 0,
          'uids': <Object>[],
          'ownerDue': 0,
          'ownerPaid': 0,
          'note': '',
          'debtors': [
            {'id': 'S1', 'name': 'مدين تجريبي', 'debt': 20000}
          ],
          'debtTotal': 20000,
        }
      ],
      'settings': <String, dynamic>{},
    };

double _num(Object? value) =>
    value is num ? value.toDouble() : double.tryParse('${value ?? ''}') ?? 0;

String _snake(String camel) => camel.replaceAllMapped(
    RegExp('[A-Z]'), (m) => '_${m.group(0)!.toLowerCase()}');

Map<String, dynamic> _closeFixture() => {
      'version': 1,
      'customers': [
        {
          'id': 'C1',
          'portalSubscriptionId': 'S1',
          'username': 'sub1',
          'name': 'مشترك تجريبي',
          'phone': '0000000001',
          'openingDebt': 10000,
          'ledgerAdjust': 0,
          'ledgerV': 1,
          'debt': 0,
        }
      ],
      'transactions': [
        {
          'id': 'CL1',
          'opId': 'CL-PAY-1',
          'customerId': 'C1',
          'type': 'income',
          'amount': 5000,
          'createdAt': '2026-02-10T10:00:00+03:00',
          'description': 'تسديد داخل الدورة',
        },
        {
          'id': 'CL2',
          'opId': 'CL-ARC-1',
          'customerId': 'C1',
          'type': 'income',
          'amount': 3000,
          'createdAt': '2026-02-11T10:00:00+03:00',
          'description': 'تسديد أرشيف',
          'archiveCycleId': 'cycle-prev',
          'archiveSubject': 'S1',
        },
      ],
      'closedPeriods': [
        {
          'id': 'cycle-prev',
          'month': '2026-01',
          'cycleFrom': '2026-01-01T00:00:00.000Z',
          'cycleTo': '2026-02-01T00:00:00.000Z',
          'closedAt': '2026-02-01T00:00:01.000Z',
          'collected': 0,
          'expenses': 0,
          'uids': <Object>[],
          'ownerDue': 0,
          'ownerPaid': 0,
          'note': '',
          'debtors': [
            {'id': 'S1', 'name': 'مشترك تجريبي', 'debt': 10000}
          ],
          'debtTotal': 10000,
        }
      ],
      'settings': <String, dynamic>{},
    };

/// دين حقيقي موزّع على كثيرات: 3000 قبل نهاية الدورة الأولى و7000 بعدها.
Map<String, dynamic> _archiveAllocationFixture() => {
      'version': 1,
      'customers': [
        {
          'id': 'C1',
          'portalSubscriptionId': 'S1',
          'username': 'sub1',
          'name': 'مشترك تجريبي',
          'phone': '0000000001',
          'openingDebt': 0,
          'ledgerAdjust': 0,
          'ledgerV': 1,
          'debt': 0,
        }
      ],
      'transactions': [
        {
          'id': 'AL1',
          'opId': 'AL-1',
          'customerId': 'C1',
          'type': 'charge',
          'amount': 3000,
          'createdAt': '2026-01-15T10:00:00+03:00',
          'description': 'دين قبل نهاية الدورة',
        },
        {
          'id': 'AL2',
          'opId': 'AL-2',
          'customerId': 'C1',
          'type': 'charge',
          'amount': 7000,
          'createdAt': '2026-03-10T10:00:00+03:00',
          'description': 'دين بعد نهاية الدورة',
        },
      ],
      'closedPeriods': [
        {
          'id': 'cycle-alloc-1',
          'opId': 'ca-1',
          'month': '2026-01',
          'cycleFrom': '2026-01-01T00:00:00.000Z',
          'cycleTo': '2026-02-01T00:00:00.000Z',
          'closedAt': '2026-02-01T00:00:01.000Z',
          'collected': 0,
          'expenses': 0,
          'uids': <Object>[],
          'ownerDue': 0,
          'ownerPaid': 0,
          'note': '',
          'debtors': [
            {'id': 'S1', 'name': 'مشترك تجريبي', 'debt': 20000}
          ],
          'debtTotal': 20000,
        },
        {
          'id': 'cycle-alloc-2',
          'opId': 'ca-2',
          'month': '2026-02',
          'cycleFrom': '2026-02-01T00:00:00.000Z',
          'cycleTo': '2026-03-01T00:00:00.000Z',
          'closedAt': '2026-03-01T00:00:01.000Z',
          'collected': 0,
          'expenses': 0,
          'uids': <Object>[],
          'ownerDue': 0,
          'ownerPaid': 0,
          'note': '',
          'debtors': [
            {'id': 'S1', 'name': 'مشترك تجريبي', 'debt': 20000}
          ],
          'debtTotal': 20000,
        },
      ],
      'settings': <String, dynamic>{},
    };

Map<String, dynamic> _auditFixture() => {
      'version': 1,
      'customers': [
        {
          'id': 'C-A',
          'portalSubscriptionId': '11516856',
          'username': 'u-a',
          'name': 'عميل تدقيق أ',
          'openingDebt': 0,
          'ledgerAdjust': 0,
          'ledgerV': 1,
          'debt': 0,
        },
        {
          'id': 'C-B',
          'portalSubscriptionId': '11517000',
          'username': 'u-b',
          'name': 'عميل تدقيق ب',
          'openingDebt': 0,
          'ledgerAdjust': 0,
          'ledgerV': 1,
          'debt': 0,
        },
        {
          'id': 'C-F',
          'portalSubscriptionId': '11865738',
          'username': 'u-f',
          'name': 'عميل تدقيق ف',
          'openingDebt': 45000,
          'ledgerAdjust': 0,
          'ledgerV': 1,
          'debt': 0,
        },
      ],
      'transactions': [
        {
          'id': 'TX-A',
          'opId': 'OP-A',
          'customerId': 'C-A',
          'type': 'income',
          'amount': 35000,
          'createdAt': '2026-01-10T10:00:00Z',
          'description': 'قبض',
        },
        {
          'id': 'TX-B',
          'opId': 'OP-B',
          'customerId': 'C-B',
          'type': 'income',
          'amount': 35000,
          'createdAt': '2026-01-10T10:05:00Z',
          'description': 'قبض',
        },
        {
          'id': 'TX-F',
          'opId': 'OP-F',
          'customerId': 'C-F',
          'type': 'waiver',
          'amount': 10000,
          'createdAt': '2026-01-10T10:10:00Z',
          'description': 'إسقاط',
        },
      ],
      'closedPeriods': <Object>[],
      'settings': <String, dynamic>{},
    };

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

  test('دفعة مالك مسددة سابقاً لا تخصم الصندوق مرتين', () async {
    final legacy = await _legacyWith(financialFixtures['owner_and_intents']!());
    await env.seed(legacy.exportBackup());
    final workflow = FinancialWorkflowService(db: env.db);
    final before = (await _projected(env)).ownerSummary;

    await legacy.payOwnerAccount(
        amount: 10000,
        opId: 'm6-set-ded',
        alreadyDeducted: true,
        note: 'دفعة سابقة خرجت من الصندوق');
    await workflow.settleOwner(
        opId: 'm6-set-ded',
        amount: 10000,
        alreadyDeducted: true,
        note: 'دفعة سابقة خرجت من الصندوق');

    _expectEquivalent(legacy, await _projected(env), 'تسديد سابق');
    final after = (await _projected(env)).ownerSummary;
    expect(after.totalDue, closeTo(before.totalDue - 10000, 0.0001));
    expect(after.cashDelta, closeTo(before.cashDelta, 0.0001),
        reason: 'الدفعة المسددة سابقاً خصمت الصندوق مرة ثانية');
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
    final legacy = await _legacyWith(_archiveFixture());
    await env.seed(legacy.exportBackup());
    final workflow = FinancialWorkflowService(db: env.db);
    final cycleKey = AppState.archiveKeyOf(legacy.closedPeriods.first);
    final beforeNet = (await _projected(env))
        .finance
        .summarize(FinRange.monthOf('2026-02'))
        .subscriptionNetFlow;

    await workflow.collectArchivedDebt(
      opId: 'm6-arc-class',
      subscriberId: 'S1',
      amount: 4000,
      archiveCycleId: cycleKey,
      allocationSnapshot: await FinancialDashboard(env.db).snapshot(),
      occurredAt: DateTime.utc(2026, 2, 5, 9, 30),
    );
    final summary = (await _projected(env))
        .finance
        .summarize(FinRange.monthOf('2026-02'));
    expect(summary.archivedDebtCollected, 4000);
    expect(summary.previousDebtCollected, greaterThanOrEqualTo(4000));
    expect(summary.subscriptionNetFlow, beforeNet,
        reason: 'تحصيل الدين السابق غيّر إيراد الاشتراكات');
  });

  test('تحصيل الأرشيف يزيد الصندوق ويخفض الدين القديم بلا ربح جديد', () async {
    final legacy = await _legacyWith(_archiveFixture());
    await env.seed(legacy.exportBackup());
    final workflow = FinancialWorkflowService(db: env.db);
    final cycleKey = AppState.archiveKeyOf(legacy.closedPeriods.first);
    final range = FinRange.monthOf('2026-02');

    Future<double> archivedRemaining() async {
      final period = await env.db.rawQuery(
          'SELECT id FROM closed_periods WHERE id = ? OR cycle_from = ? LIMIT 1',
          [cycleKey, cycleKey]);
      final debtor = await env.db.rawQuery(
          'SELECT debt FROM closed_period_debtors WHERE period_id = ? AND subscriber_id = ? LIMIT 1',
          ['${period.first['id']}', 'S1']);
      final collected = await env.db.rawQuery(
          "SELECT COALESCE(SUM(amount), 0) AS s FROM transactions WHERE archive_cycle_id = ? AND archive_subject = ? AND typeof(amount) IN ('integer','real')",
          [cycleKey, 'S1']);
      return ((debtor.first['debt'] as num).toDouble()) -
          ((collected.first['s'] as num?)?.toDouble() ?? 0);
    }

    final before = (await _projected(env)).finance.summarize(range);
    final beforeRemaining = await archivedRemaining();
    expect(beforeRemaining, greaterThan(4000));

    await workflow.collectArchivedDebt(
      opId: 'm6-arc-cash',
      subscriberId: 'S1',
      amount: 4000,
      archiveCycleId: cycleKey,
      allocationSnapshot: await FinancialDashboard(env.db).snapshot(),
      occurredAt: DateTime.utc(2026, 2, 5, 9, 30),
    );

    final after = (await _projected(env)).finance.summarize(range);
    expect(after.cashBoxFlow, closeTo(before.cashBoxFlow + 4000, 0.0001),
        reason: 'التحصيل لم يزد الصندوق');
    expect(after.previousDebtCollected,
        closeTo(before.previousDebtCollected + 4000, 0.0001));
    expect(after.archivedDebtCollected,
        closeTo(before.archivedDebtCollected + 4000, 0.0001));
    expect(after.subscriptionNetFlow, closeTo(before.subscriptionNetFlow, 0.0001),
        reason: 'تحصيل الدين القديم احتُسب إيراداً للدورة الجديدة');
    expect(after.accrualRevenue, closeTo(before.accrualRevenue, 0.0001),
        reason: 'تحصيل الدين القديم احتُسب ربحاً جديداً');
    expect(await archivedRemaining(), closeTo(beforeRemaining - 4000, 0.0001),
        reason: 'الدين القديم لم ينقص');
  });

  test('تحصيل الأرشيف: جزئي وكامل، رفض الزيادة، وحفظ التاريخ', () async {
    final legacy = await _legacyWith(_archiveFixture());
    await env.seed(legacy.exportBackup());
    final workflow = FinancialWorkflowService(db: env.db);
    final cycleKey = AppState.archiveKeyOf(legacy.closedPeriods.first);
    final periodBefore = jsonEncode(legacy.closedPeriods.first);

    var before = _txIds(legacy);
    await legacy.payArchivedDebt(
        cycleKey: cycleKey,
        debtorId: 'S1',
        amount: 5000,
        opId: 'm6-arc-1',
        account: FinanceAccount.card);
    var created = _newTx(legacy, before).single;
    await workflow.collectArchivedDebt(
      opId: 'm6-arc-1',
      subscriberId: 'S1',
      amount: 5000,
      archiveCycleId: cycleKey,
      allocationSnapshot: await FinancialDashboard(env.db).snapshot(),
      fundingAccount: 'card',
      occurredAt: DateTime.parse('${created['createdAt']}'),
    );
    _expectEquivalent(legacy, await _projected(env), 'أرشيف جزئي');

    before = _txIds(legacy);
    await legacy.payArchivedDebt(
        cycleKey: cycleKey,
        debtorId: 'S1',
        amount: 15000,
        opId: 'm6-arc-2',
        account: FinanceAccount.card);
    created = _newTx(legacy, before).single;
    await workflow.collectArchivedDebt(
      opId: 'm6-arc-2',
      subscriberId: 'S1',
      amount: 15000,
      archiveCycleId: cycleKey,
      allocationSnapshot: await FinancialDashboard(env.db).snapshot(),
      fundingAccount: 'card',
      occurredAt: DateTime.parse('${created['createdAt']}'),
    );
    _expectEquivalent(legacy, await _projected(env), 'أرشيف كامل');

    // زيادة على المتبقي: يرفض الطرفان.
    await expectLater(
      legacy.payArchivedDebt(
          cycleKey: cycleKey, debtorId: 'S1', amount: 99999, opId: 'm6-arc-over'),
      throwsStateError,
    );
    await expectLater(
      workflow.collectArchivedDebt(
          opId: 'm6-arc-over',
          subscriberId: 'S1',
          amount: 99999,
          archiveCycleId: cycleKey,
          allocationSnapshot: await FinancialDashboard(env.db).snapshot()),
      throwsStateError,
    );

    // السجل التاريخي للدورة لم يتغيّر.
    expect(jsonEncode(legacy.closedPeriods.first), periodBefore);
    final stored = await env.db.query('closed_periods',
        where: 'id = ?', whereArgs: ['cycle-arc-1']);
    expect(stored.single['raw_json'], periodBefore);
  });

  test('تخصيص دين الأرشيف: كثيرات الدين وحدود دورتين', () async {
    final legacy = await _legacyWith(_archiveAllocationFixture());
    await env.seed(legacy.exportBackup());
    final workflow = FinancialWorkflowService(db: env.db);
    final period1 = legacy.closedPeriods
        .firstWhere((p) => '${p['id']}' == 'cycle-alloc-1');
    final period2 = legacy.closedPeriods
        .firstWhere((p) => '${p['id']}' == 'cycle-alloc-2');
    final key = AppState.archiveKeyOf(period1);

    // 3000 نشأت قبل نهاية الدورة و7000 بعدها → المؤهل 3000 لا 10000.
    expect(legacy.archiveAllowed(period1, 'S1'), 3000);
    expect(legacy.archiveAllowed(period2, 'S1'), 3000);

    final snapshot = await FinancialDashboard(env.db).snapshot();
    await expectLater(
      workflow.collectArchivedDebt(
          opId: 'alloc-over-1',
          subscriberId: 'S1',
          amount: 3001,
          archiveCycleId: key,
          allocationSnapshot: snapshot),
      throwsStateError,
    );
    await expectLater(
      legacy.payArchivedDebt(
          cycleKey: key, debtorId: 'S1', amount: 3001, opId: 'alloc-over-legacy'),
      throwsStateError,
    );

    var before = _txIds(legacy);
    await legacy.payArchivedDebt(
        cycleKey: key, debtorId: 'S1', amount: 1000, opId: 'alloc-p1');
    final created = _newTx(legacy, before).single;
    await workflow.collectArchivedDebt(
      opId: 'alloc-p1',
      subscriberId: 'S1',
      amount: 1000,
      archiveCycleId: key,
      allocationSnapshot: snapshot,
      occurredAt: DateTime.parse('${created['createdAt']}'),
    );
    _expectEquivalent(legacy, await _projected(env), 'أرشيف تخصيص جزئي');
    expect(legacy.archiveAllowed(period1, 'S1'), 2000);

    before = _txIds(legacy);
    await legacy.payArchivedDebt(
        cycleKey: key, debtorId: 'S1', amount: 2000, opId: 'alloc-p2');
    final created2 = _newTx(legacy, before).single;
    await workflow.collectArchivedDebt(
      opId: 'alloc-p2',
      subscriberId: 'S1',
      amount: 2000,
      archiveCycleId: key,
      allocationSnapshot: await FinancialDashboard(env.db).snapshot(),
      occurredAt: DateTime.parse('${created2['createdAt']}'),
    );
    _expectEquivalent(legacy, await _projected(env), 'أرشيف تخصيص كامل');
    expect(legacy.archiveAllowed(period1, 'S1'), 0);

    final replay = await workflow.collectArchivedDebt(
        opId: 'alloc-p2',
        subscriberId: 'S1',
        amount: 2000,
        archiveCycleId: key);
    expect(replay.replayed, isTrue);
    expect(
        await env.db.query('transactions',
            where: 'archive_cycle_id = ?', whereArgs: [key]),
        hasLength(2));
  });

  test('لقطة تخصيص قديمة تُرفض بلا أثر مالي', () async {
    final legacy = await _legacyWith(_archiveAllocationFixture());
    await env.seed(legacy.exportBackup());
    final workflow = FinancialWorkflowService(db: env.db);
    final key = AppState.archiveKeyOf(legacy.closedPeriods.first);
    final snapshot = await FinancialDashboard(env.db).snapshot();

    // كاتب آخر يغيّر السجل بعد أخذ اللقطة.
    await UnitOfWork(env.db).run((txn) async {
      await txn.insert('transactions', {
        'row_uid': 'concurrent:1',
        'legacy_seq': 500000,
        'origin': 'new',
        'id': 'CONC-1',
        'op_id': 'CONC-OP-1',
        'kind': 'charge',
        'raw_type': 'charge',
        'amount': 1000.0,
        'occurred_at_raw': '2026-02-15T10:00:00.000Z',
        'occurred_at_utc': '2026-02-15T10:00:00.000Z',
        'subscriber_id': 'C1',
        'source': 'local',
        'raw_json':
            '{"id":"CONC-1","type":"charge","amount":1000,"createdAt":"2026-02-15T10:00:00.000Z"}',
        'created_at': 'now',
      });
    });

    await expectLater(
      workflow.collectArchivedDebt(
          opId: 'stale-alloc',
          subscriberId: 'S1',
          amount: 100,
          archiveCycleId: key,
          allocationSnapshot: snapshot),
      throwsA(isA<StaleAllocationSnapshotException>()),
    );
    expect(
        await env.db.query('transactions',
            where: 'op_id = ?', whereArgs: ['stale-alloc']),
        isEmpty);

    final fresh = await FinancialDashboard(env.db).snapshot();
    final outcome = await workflow.collectArchivedDebt(
        opId: 'fresh-alloc',
        subscriberId: 'S1',
        amount: 100,
        archiveCycleId: key,
        allocationSnapshot: fresh);
    expect(outcome.state, OperationState.committed);
  });

  test('هوية عميل غامضة تُرفض ولا تُسند لدين خاطئ', () async {
    for (final id in ['C1', 'C2']) {
      await env.db.insert('subscribers', {
        'id': id,
        'portal_subscription_id': 'S1',
        'username': 'user-$id',
        'legacy_seq': id == 'C1' ? 0 : 1,
        'raw_json': '{}',
        'created_at': '',
        'updated_at': '',
      });
    }
    final workflow = FinancialWorkflowService(db: env.db);
    await expectLater(
      workflow.recordPayment(opId: 'amb-1', subscriberId: 'S1', amount: 100),
      throwsA(isA<AmbiguousSubscriberException>()),
    );
    expect(await env.db.query('transactions'), isEmpty);
  });

  test('تسوية الترحيل لصف غير مرحَّل (ledgerV != 1) في تخصيص الأرشيف',
      () async {
    final fixture = {
      'version': 1,
      'customers': [
        {
          'id': 'C1',
          'portalSubscriptionId': 'S1',
          'username': 'sub1',
          'name': 'مشترك تجريبي',
          'openingDebt': 0,
          'debt': 12000,
        }
      ],
      'transactions': [
        {
          'id': 'LG1',
          'opId': 'LG-1',
          'customerId': 'C1',
          'type': 'income',
          'amount': 5000,
          'createdAt': '2026-01-10T10:00:00+03:00',
        }
      ],
      'closedPeriods': [
        {
          'id': 'cycle-legacy-1',
          'month': '2026-01',
          'cycleFrom': '2026-01-01T00:00:00.000Z',
          'cycleTo': '2026-02-01T00:00:00.000Z',
          'closedAt': '2026-02-01T00:00:01.000Z',
          'uids': <Object>[],
          'debtors': [
            {'id': 'S1', 'name': 'مشترك تجريبي', 'debt': 20000}
          ],
          'debtTotal': 20000,
        }
      ],
      'settings': <String, dynamic>{},
    };
    final legacy = await _legacyWith(fixture);
    await env.seed(legacy.exportBackup());
    final workflow = FinancialWorkflowService(db: env.db);
    final period = legacy.closedPeriods.first;
    final key = AppState.archiveKeyOf(period);
    final allowed = legacy.archiveAllowed(period, 'S1');
    expect(allowed, 12000);

    final snapshot = await FinancialDashboard(env.db).snapshot();
    await expectLater(
      workflow.collectArchivedDebt(
          opId: 'lg-over',
          subscriberId: 'S1',
          amount: allowed + 1,
          archiveCycleId: key,
          allocationSnapshot: snapshot),
      throwsStateError,
    );
    final outcome = await workflow.collectArchivedDebt(
        opId: 'lg-ok',
        subscriberId: 'S1',
        amount: allowed,
        archiveCycleId: key,
        allocationSnapshot: snapshot);
    expect(outcome.state, OperationState.committed);
  });

  test('تخصيص الأرشيف: تصحيح، دورة ثانية، وإصدار يغطي الحدود والهوية',
      () async {
    final legacy = await _legacyWith(_archiveAllocationFixture());
    await env.seed(legacy.exportBackup());
    final workflow = FinancialWorkflowService(db: env.db);
    final period1 = legacy.closedPeriods
        .firstWhere((p) => '${p['id']}' == 'cycle-alloc-1');
    final period2 = legacy.closedPeriods
        .firstWhere((p) => '${p['id']}' == 'cycle-alloc-2');
    final key1 = AppState.archiveKeyOf(period1);
    final key2 = AppState.archiveKeyOf(period2);

    var before = _txIds(legacy);
    await legacy.payArchivedDebt(
        cycleKey: key1, debtorId: 'S1', amount: 1000, opId: 'corr-p1');
    final paid = _newTx(legacy, before).single;
    await workflow.collectArchivedDebt(
      opId: 'corr-p1',
      subscriberId: 'S1',
      amount: 1000,
      archiveCycleId: key1,
      allocationSnapshot: await FinancialDashboard(env.db).snapshot(),
      occurredAt: DateTime.parse('${paid['createdAt']}'),
    );
    _expectEquivalent(legacy, await _projected(env), 'أرشيف قبل التصحيح');

    before = _txIds(legacy);
    await legacy.addDebtOp('S1', 2000, opId: 'corr-charge');
    final charge = _newTx(legacy, before).single;
    await workflow.recordCharge(
        opId: 'corr-charge',
        subscriberId: 'S1',
        amount: 2000,
        occurredAt: DateTime.parse('${charge['createdAt']}'));
    _expectEquivalent(legacy, await _projected(env), 'بعد تصحيح الدين');

    final allowed1 = legacy.archiveAllowed(period1, 'S1');
    final allowed2 = legacy.archiveAllowed(period2, 'S1');
    final snapshot = await FinancialDashboard(env.db).snapshot();
    for (final entry in [(key1, allowed1), (key2, allowed2)]) {
      await expectLater(
        workflow.collectArchivedDebt(
            opId: 'over-${entry.$1}',
            subscriberId: 'S1',
            amount: entry.$2 + 1,
            archiveCycleId: entry.$1,
            allocationSnapshot: snapshot),
        throwsStateError,
      );
    }
    await legacy.payArchivedDebt(
        cycleKey: key2, debtorId: 'S1', amount: allowed2, opId: 'corr-ok2');
    await workflow.collectArchivedDebt(
        opId: 'corr-ok2',
        subscriberId: 'S1',
        amount: allowed2,
        archiveCycleId: key2,
        allocationSnapshot: snapshot);
    _expectEquivalent(legacy, await _projected(env), 'تحصيل الدورة الثانية');

    // تغيير حدود دورة مقفلة يُبطل اللقطة.
    final boundarySnapshot = await FinancialDashboard(env.db).snapshot();
    await env.db.update('closed_periods',
        {'cycle_to': '2026-02-02T00:00:00.000Z'},
        where: 'id = ?', whereArgs: ['cycle-alloc-1']);
    await expectLater(
      workflow.collectArchivedDebt(
          opId: 'boundary-stale',
          subscriberId: 'S1',
          amount: 1,
          archiveCycleId: key1,
          allocationSnapshot: boundarySnapshot),
      throwsA(isA<StaleAllocationSnapshotException>()),
    );

    // تغيير ربط الهوية يُبطل اللقطة.
    final identitySnapshot = await FinancialDashboard(env.db).snapshot();
    await env.db.update('subscribers', {'portal_subscription_id': 'S1-renamed'},
        where: 'id = ?', whereArgs: ['C1']);
    await expectLater(
      workflow.collectArchivedDebt(
          opId: 'identity-stale',
          subscriberId: 'S1',
          amount: 1,
          archiveCycleId: key1,
          allocationSnapshot: identitySnapshot),
      throwsA(isA<StaleAllocationSnapshotException>()),
    );
  });

  test('تصحيح التدقيق: تكافؤ مع applyAuditCorrections وحفظ الأصل', () async {
    final legacy = await _legacyWith(_auditFixture());
    final plan = legacy.auditCorrectionPlan();
    expect(plan.ok, isTrue, reason: '${plan.conflicts}');
    await env.seed(legacy.exportBackup());
    final workflow = FinancialWorkflowService(db: env.db);

    await legacy.applyAuditCorrections(confirmed: plan);
    final stamp = DateTime.parse(
        '${((legacy.settings['auditCorrections'] as Map)[auditCorrectionId] as Map)['at']}');
    await workflow.applyAuditCorrection(plan: plan, occurredAt: stamp);

    _expectEquivalent(legacy, await _projected(env), 'تصحيح تدقيق');

    final original = await env.db.query('transactions',
        where: 'id = ?', whereArgs: ['TX-F']);
    expect(original, hasLength(1));
    expect('${original.single['raw_type']}', 'income');
    expect(original.single['prior_debt_payment'], 1);
    expect(await env.db.query('audit_corrections'), hasLength(1));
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
      debtors: [(id: 'S1', name: 'مشترك تجريبي 1', debt: 15000, phone: '07701234567')],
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

  test('إقفال دورة: مقارنة مع AppState.closeCycle', () async {
    final legacy = await _legacyWith(_closeFixture());
    await env.seed(legacy.exportBackup());
    final workflow = FinancialWorkflowService(db: env.db);

    final finance = legacy.finance; // يضبط حدود الدورات
    final range = FinRange.cycle();
    final cycleTo = BaghdadTime.nowWall();
    final rangeToClose = FinRange(range.from, cycleTo);
    final summary = legacy.cycleSummary(rangeToClose);
    final debtors = legacy.currentDebtors();
    final uids = {for (final t in finance.query(range: rangeToClose)) t.uid};

    await legacy.closeCycle(
      ownerDue: 5000,
      ownerPaid: 4000,
      note: 'إقفال M6',
      expectedFrom: range.from,
    );
    final period = legacy.closedPeriods
        .lastWhere((p) => '${p['id']}' != 'cycle-prev');

    await workflow.recordClosedPeriod(ClosedPeriodInput(
      id: '${period['id']}',
      opId: 'm6-close-eq',
      month: '${period['month']}',
      cycleFrom: DateTime.parse('${period['cycleFrom']}'),
      cycleTo: DateTime.parse('${period['cycleTo']}'),
      summary: {
        for (final entry in summary.entries)
          entry.key: _num(entry.value),
      },
      debtors: [
        for (final d in debtors)
          (id: '${d['id']}', name: '${d['name'] ?? ''}', debt: _num(d['debt']), phone: '${d['phone'] ?? ''}')
      ],
      uids: uids,
      ownerDue: 5000,
      ownerPaid: 4000,
      note: 'إقفال M6',
    ));

    _expectEquivalent(legacy, await _projected(env), 'إقفال دورة');

    final stored = (await env.db.query('closed_periods',
            where: 'id = ?', whereArgs: ['${period['id']}']))
        .single;
    for (final key in const [
      'collected', 'expenses', 'portalFunding', 'activationCosts',
      'activationsAmount', 'priorDebtCollected', 'currentDebtCollected',
      'rebateReceived', 'archivedDebtCollected', 'netCashFlow',
      'previousDebtCollected', 'subscriptionNetFlow',
    ]) {
      expect(_num(stored[_snake(key)]), closeTo(_num(period[key]), 0.0001),
          reason: key);
    }
    expect(stored['activations'], period['activations']);
    expect('${stored['cycle_from']}', '${period['cycleFrom']}');
    expect(
        DateTime.parse('${stored['cycle_to']}')
            .difference(DateTime.parse('${period['cycleTo']}'))
            .inSeconds
            .abs(),
        lessThanOrEqualTo(2));
    final storedDebtors = await env.db.query('closed_period_debtors',
        where: 'period_id = ?', whereArgs: ['${period['id']}']);
    expect(
      {for (final d in storedDebtors) '${d['subscriber_id']}': _num(d['debt'])},
      {
        for (final d in (period['debtors'] as List).cast<Map>())
          '${d['id']}': _num(d['debt'])
      },
    );
    final storedUids = {
      for (final u in await env.db.query('closed_period_uids',
          where: 'period_id = ?', whereArgs: ['${period['id']}']))
        '${u['uid']}'
    };
    expect(storedUids, uids);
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

  test('حواف: صفر مبلغ، تكرار، ورصيد قديم', () async {
    final legacy = await _legacyWith(financialFixtures['local_ledger']!());
    await env.seed(legacy.exportBackup());
    final workflow = FinancialWorkflowService(db: env.db);

    // صفر: القديم يتجاهل بصمت، والمسار الجديد يرفض صراحةً (لا حركة مالية).
    final before = legacy.transactions.length;
    await legacy.addPayment('S1', 0, opId: 'zero-1');
    expect(legacy.transactions.length, before);
    expect(
      () => workflow.recordPayment(
          opId: 'zero-1', subscriberId: 'S1', amount: 0),
      throwsArgumentError,
    );
    expect(await env.db.query('transactions'), hasLength(before));

    // تكرار نفس العملية: نتيجة واحدة بلا أثر ثانٍ.
    await workflow.recordPayment(
        opId: 'dup-1', subscriberId: 'S1', amount: 500);
    final replay = await workflow.recordPayment(
        opId: 'dup-1', subscriberId: 'S1', amount: 500);
    expect(replay.replayed, isTrue);
    expect(
        await env.db.query('transactions',
            where: 'op_id = ?', whereArgs: ['dup-1']),
        hasLength(1));

    // رصيد قديم: شرط مسبق خاطئ يرفض بلا كتابة.
    await expectLater(
      workflow.recordPayment(
          opId: 'stale-1',
          subscriberId: 'S1',
          amount: 100,
          expectedDebt: 999999),
      throwsA(isA<StaleBalanceException>()),
    );
    expect(
        await env.db.query('transactions',
            where: 'op_id = ?', whereArgs: ['stale-1']),
        isEmpty);
  });

  test('1000 عملية مختلطة: بصمة قديم/علائقي بعد كل عملية', () async {
    final legacy = await _legacyWith(financialFixtures['local_ledger']!());
    await env.seed(legacy.exportBackup());
    final workflow = FinancialWorkflowService(db: env.db);
    final comparator = await _newApp();
    final random = Random(1234);

    for (var i = 0; i < 1000; i++) {
      final opId = 'mx-$i';
      final subject = ['S1', 'S2'][random.nextInt(2)];
      final amount = (random.nextInt(40) + 1) * 100.0;
      final kind = random.nextInt(5);
      final before = _txIds(legacy);
      final wall = DateTime.utc(2026, 3, 1).add(Duration(minutes: i));

      switch (kind) {
        case 0:
          await legacy.addPayment(subject, amount, opId: opId);
          final created = _newTx(legacy, before).single;
          await workflow.recordPayment(
              opId: opId,
              subscriberId: subject,
              amount: amount,
              occurredAt: DateTime.parse('${created['createdAt']}'));
          break;
        case 1:
          await legacy.addDebtOp(subject, amount, opId: opId);
          final created = _newTx(legacy, before).single;
          await workflow.recordCharge(
              opId: opId,
              subscriberId: subject,
              amount: amount,
              occurredAt: DateTime.parse('${created['createdAt']}'));
          break;
        case 2:
          await legacy.addExpense(
              category: 'نقل',
              amount: amount,
              opId: opId,
              recordedWall: wall);
          final created = _newTx(legacy, before).single;
          await workflow.recordExpense(
              opId: opId,
              amount: amount,
              category: 'نقل',
              occurredAt: DateTime.parse('${created['createdAt']}'));
          break;
        case 3:
          await legacy.addRebate(
              amount: amount,
              forMonth: '2026-03',
              opId: opId,
              recordedWall: wall);
          final created = _newTx(legacy, before).single;
          await workflow.recordRebate(
              opId: opId,
              amount: amount,
              forMonth: '2026-03',
              occurredAt: DateTime.parse('${created['createdAt']}'));
          break;
        default:
          await legacy.addOwnerEntry(
              kind: 'capitalIn',
              amount: amount,
              date: '2026-03-01',
              opId: opId);
          await workflow.recordOwnerEntry(
              opId: opId,
              kind: 'capitalIn',
              amount: amount,
              date: '2026-03-01');
      }

      final projected =
          await env.read(const LegacyStateProjector().project);
      // إعادة استخدام نفس كائن AppState: نصفّر الحالة فقط (لا كتابة فوق بيانات).
      comparator.localState = {
        'version': 1,
        'customers': <Object>[],
        'transactions': <Object>[],
        'closedPeriods': <Object>[],
        'settings': <String, dynamic>{},
      };
      await comparator.importBackup(projected, merge: false);
      final diff = financialDiff(
        captureFinancialFingerprint(legacy),
        captureFinancialFingerprint(comparator),
      );
      expect(diff, isEmpty,
          reason:
              'اختلاف بعد العملية $i (نوع $kind):\n${diff.take(20).join('\n')}');
    }
  }, timeout: const Timeout(Duration(minutes: 15)));
}

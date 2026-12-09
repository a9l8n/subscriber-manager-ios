// مطابقة صناديق المالك وسير العمل الذكي وتعديل الدين: نفس الخطوات على التطبيق
// وعلى السيرفر من نفس البيانات الاصطناعية ثم مقارنة النتائج.
@Tags(['integration'])
library;

import 'dart:io';
import 'dart:math';

import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:wakeel_app/data/db/unit_of_work.dart';
import 'package:wakeel_app/data/import/relational_state_writer.dart';
import 'package:wakeel_app/data/write/financial_write_session.dart';
import 'package:wakeel_app/server/agent_identity.dart';
import 'package:wakeel_app/server/api_server.dart';
import 'package:wakeel_app/server/domain/domain_routes.dart';
import 'package:wakeel_app/services/app_state.dart';
import 'package:wakeel_app/services/central/central_api_client.dart';
import 'package:wakeel_app/services/central/central_session.dart';
import 'package:wakeel_app/services/central/finance_api.dart';
import 'package:wakeel_app/services/finance/finance_time.dart';
import 'package:wakeel_app/services/finance/owner_reconciliation.dart';
import 'package:wakeel_app/services/finance/smart_workflow.dart';
import 'package:wakeel_app/services/ftth_api.dart';

import '../support/relational_env.dart';

class _Portal implements PortalAuthenticator {
  @override
  Future<AgentIdentity> authenticate(
          {required String username, required String password}) async =>
      const AgentIdentity(
          portalAccountId: 'P-1', agentName: 'وكيل اصطناعي', partnerId: '1');
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  // ربط الاختبار يحجب HTTP؛ السيرفر هنا محلي على loopback.
  setUpAll(() => HttpOverrides.global = null);
  late RelationalEnv env;
  late MilanoApiServer server;
  late FinanceApi api;
  late AppState app;
  var names = 0, keys = 0;
  String key() => 'k${keys++}';
  final month = () {
    final n = DateTime.now().toUtc().add(const Duration(hours: 3));
    return '${n.year}-${n.month.toString().padLeft(2, '0')}';
  }();

  setUp(() async {
    env = RelationalEnv();
    await env.setUp();
    app = AppState.forTest(
      api: FtthApi(client: MockClient((_) async => http.Response('{}', 404))),
      dbName: 'bench_${DateTime.now().microsecondsSinceEpoch}_${names++}.db',
    );
    app.notifier = (id, title, body, {String payload = ''}) async {};
    await app.loadLocal();
    await app.importBackup({
      'version': 1,
      'customers': [
        {'id': 'C1', 'name': 'أول', 'openingDebt': 20000, 'ledgerV': 1},
      ],
      'transactions': <Map<String, dynamic>>[],
      'closedPeriods': <Map<String, dynamic>>[],
      'settings': <String, dynamic>{},
    }, merge: false);
    await app.addOwnerEntry(
        kind: 'capitalIn', amount: 100000, date: '2026-01-05', opId: 'o1');
    await env.db.transaction((txn) => const RelationalStateWriter()
        .write(txn, app.exportBackup(), sourceFingerprint: 'bench'));
    server = MilanoApiServer(
      db: env.db,
      portalAuthenticator: _Portal(),
      random: Random(7),
      extraRoutes: centralDomainRoutes(env.db),
    );
    await server.start();
    final store = MemorySessionStore();
    final client = CentralApiClient(
        config: CentralApiConfig([server.baseUri]), tokens: store);
    await CentralSessionService(client: client, store: store)
        .login(username: 'a', password: 'b', deviceName: 'اختبار');
    api = FinanceApi(client);
  });

  tearDown(() async {
    await server.close();
    await env.tearDown();
  });

  Map<String, num> numbers(Object? raw) =>
      {for (final e in (raw as Map).entries) '${e.key}': e.value as num};

  Future<void> sameBalances() async {
    final view = await api.reconciliation();
    expect(numbers(view['expected']), {
      for (final e in app.ownerExpectedBalances.entries) e.key.name: e.value
    });
    expect(view['inputs'], app.ownerComparisonInputs);
  }

  test('الافتتاحي والجرد وحركات العمل ثم التصفير واسترجاعه كالتطبيق', () async {
    final start = DateTime.utc(2026, 1, 1);
    await app.saveOwnerOpening(
        start, {BoxAccount.cash: 500000, BoxAccount.portal: 80000});
    await api.reconcile(
        'opening',
        {
          'date': '2026-01-01',
          'amounts': {'cash': 500000, 'portal': 80000},
        },
        idempotencyKey: key());
    await sameBalances();

    Future<void> work(WorkKind kind, int amount,
        {String? account, String item = '', int? salePrice}) async {
      await app.saveSmartWork(
          id: 'w${keys++}',
          kind: kind,
          amount: amount,
          month: month,
          account: account,
          item: item,
          salePrice: salePrice);
      await api.smartWork({
        'kind': kind.name,
        'amount': amount,
        'month': month,
        'account': account,
        'item': item,
        'salePrice': salePrice,
      }, idempotencyKey: key());
    }

    await work(WorkKind.rebate, 200000, account: 'cash');
    await work(WorkKind.planSalary, 90000);
    await work(WorkKind.salary, 40000, account: 'cash');
    await work(WorkKind.topUp, 50000, account: 'cash');
    await work(WorkKind.itemBuy, 15000,
        account: 'cash', item: 'سبليتر', salePrice: 25000);
    await sameBalances();
    // تجاوز الراتب المتبقي مرفوض في الجهتين ولا يُكتب.
    final before = (await env.db.query('transactions')).length;
    await expectLater(work(WorkKind.salary, 60000, account: 'cash'),
        throwsA(anything));
    expect((await env.db.query('transactions')).length, before);

    await app.saveOwnerMatch('m1', {BoxAccount.cash: 590000});
    await api.reconcile(
        'matches',
        {
          'amounts': {'cash': 590000},
        },
        idempotencyKey: key());

    await app.resetOwnerFinance('r1',
        revision: app.financeResetRevision,
        zero: {BoxAccount.cash},
        closeOwnerCycle: true,
        carryCapital: true);
    final preview = await api.reconciliation();
    await api.reconcile(
        'reset',
        {
          'revision': preview['resetRevision'],
          'zero': ['cash'],
          'closeOwnerCycle': true,
          'carryCapital': true,
        },
        idempotencyKey: key());
    await sameBalances();
    expect((await api.owner())['summary']['totalDue'],
        app.ownerSummary.totalDue);

    await expectLater(
        api.reconcile(
            'reset',
            {
              'revision': preview['resetRevision'],
              'zero': ['cash'],
            },
            idempotencyKey: key()),
        throwsA(isA<CentralApiException>()),
        reason: 'معاينة قديمة');

    await app.restoreLastOwnerReset('r1', 'undo1');
    final resetId = (await api.reconciliation())['resetHistory'].last['id'];
    await api.reconcile('restore', {'resetId': resetId}, idempotencyKey: key());
    await sameBalances();
    expect((await api.owner())['summary']['totalDue'],
        app.ownerSummary.totalDue);
  });

  test('إلغاء مصروف يخرجه من الملخص كحذف التطبيق، والصف يبقى', () async {
    await api.expense({'amount': 7000, 'category': 'نقل'},
        idempotencyKey: key());
    await app.addExpense(category: 'نقل', amount: 7000);
    Future<num> spent() async =>
        (await api.summary(month: month))['expenses'] as num;
    expect(await spent(), 7000);
    final row = (await env.db.query('transactions')).single;

    await api.removeEntry('${row['row_uid']}', 'مكرر',
        idempotencyKey: 'rm');
    await api.removeEntry('${row['row_uid']}', 'مكرر',
        idempotencyKey: 'rm');
    await app.deleteExpense(app.transactions.single);

    expect(await spent(), app.finance.summarize(FinRange.monthOf(month)).expenses);
    expect(await spent(), 0);
    expect(await env.db.query('transactions'), hasLength(1));
    await expectLater(
        api.removeEntry('${row['row_uid']}', 'ثانية', idempotencyKey: key()),
        throwsA(isA<CentralApiException>()));
  });

  test('تعديل الدين إلى قيمة محددة', () async {
    Future<double> debt() => UnitOfWork(env.db)
        .run((txn) => FinancialWriteSession(txn).totalDebtFor('local:C1'));
    await api.adjustDebt({'subscriberId': 'local:C1', 'target': 12000},
        idempotencyKey: 'adj');
    await api.adjustDebt({'subscriberId': 'local:C1', 'target': 12000},
        idempotencyKey: 'adj');
    await app.setDebt('local:C1', 12000);

    expect(await debt(), 12000);
    expect(app.debtForCustomer(app.customers.single), 12000);
    final row = (await env.db.query('transactions')).single;
    expect([row['raw_type'], row['amount']], ['waiver', 8000]);
    await expectLater(
        api.adjustDebt(
            {'subscriberId': 'local:C1', 'target': 1, 'expectedDebt': 999},
            idempotencyKey: key()),
        throwsA(isA<CentralApiException>()));
  });
}

// دورة مالية كاملة مركزياً: معاملات ← إقفال حساب ← دورة جديدة ← معاملات ← أرشيف وتقارير،
// وتطابق النتائج بين جهازين (نفس المحرك) دون حذف أي سجل تاريخي.
@Tags(['integration'])
library;

import 'dart:convert';
import 'dart:io';
import 'dart:math';

import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:wakeel_app/data/import/relational_state_writer.dart';
import 'package:wakeel_app/server/agent_identity.dart';
import 'package:wakeel_app/server/api_server.dart';
import 'package:wakeel_app/server/domain/domain_routes.dart';
import 'package:wakeel_app/services/app_state.dart';
import 'package:wakeel_app/services/central/central_api_client.dart';
import 'package:wakeel_app/services/central/central_app_ops.dart';
import 'package:wakeel_app/services/central/central_repositories.dart';
import 'package:wakeel_app/services/central/central_session.dart';
import 'package:wakeel_app/services/finance/finance_time.dart';
import 'package:wakeel_app/services/ftth_api.dart';
import 'package:wakeel_app/services/finance/finance_engine.dart';

import '../support/relational_env.dart';

class _Portal implements PortalAuthenticator {
  @override
  Future<AgentIdentity> authenticate(
          {required String username, required String password}) async =>
      const AgentIdentity(
          portalAccountId: 'P-1', agentName: 'وكيل اصطناعي', partnerId: '1');
}

Map<String, dynamic> _customer(String id,
        {String portal = '',
        String username = '',
        required String name,
        double opening = 0}) =>
    {
      'id': id,
      'portalSubscriptionId': portal,
      'username': username,
      'name': name,
      'openingDebt': opening,
      'ledgerV': 1,
      'debt': opening,
    };

Map<String, dynamic> _state() => {
      'version': 1,
      'customers': [
        _customer('C1', portal: 'S1', name: 'أول', opening: 20000),
        _customer('C2', username: 'second', name: 'ثان', opening: 15000),
        _customer('C3', name: 'ثالث', opening: 9000),
      ],
      'transactions': [
        {
          'id': '1',
          'type': 'income',
          'amount': 5000,
          'customerId': 'C1',
          'createdAt': '2026-01-10T10:00:00+03:00'
        },
      ],
      'closedPeriods': <Map<String, dynamic>>[],
      'settings': {
        'ftthDebtBase': {
          'S5': {'b': 11000, 'c': 0}
        },
        'ftthDebts': {'S5': 11000},
        'themeMode': 'dark',
      },
    };

final List<Map<String, dynamic>> _subs = [
  for (final (id, username, name) in [
    ('S1', 'first', 'أول'),
    ('S2', 'second', 'ثان بالبوابة'),
    ('S5', 'fifth', 'خامس'),
  ])
    {
      'self': {'id': id},
      'username': username,
      'customer': {'displayValue': name},
    }
];


void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  setUpAll(() => HttpOverrides.global = null);
  late RelationalEnv env;
  late MilanoApiServer server;
  late AppState a; // جهاز المكتب (Windows)
  late AppState b; // جهاز آخر (Android/iOS) على نفس السيرفر
  var names = 0;

  AppState fresh() => AppState.forTest(
        api: FtthApi(client: MockClient((_) async => http.Response('{}', 404))),
        dbName: 'lifecycle_${DateTime.now().microsecondsSinceEpoch}_${names++}.db',
      )..notifier = (id, title, body, {String payload = ''}) async {};

  Future<AppState> device() async {
    final store = MemorySessionStore();
    final client = CentralApiClient(
        config: CentralApiConfig([server.baseUri]), tokens: store);
    final repos = CentralRepositories(client: client, store: store);
    await repos.session.login(username: 'a', password: 'b', deviceName: 'جهاز');
    final app = fresh();
    await app.attachCentral(CentralAppOps(repos));
    AppState.centralAdopted = false;
    return app;
  }

  setUp(() async {
    SharedPreferences.setMockInitialValues({});
    AppState.centralAdopted = false;
    env = RelationalEnv();
    await env.setUp();
    final seed = fresh();
    await seed.loadLocal();
    await seed.importBackup(_state(), merge: false);
    seed.subs = _subs;
    await seed.addOwnerEntry(
        kind: 'capitalIn', amount: 100000, date: '2026-01-05', opId: 'o1');
    await env.db.transaction((txn) => const RelationalStateWriter()
        .write(txn, seed.exportBackup(), sourceFingerprint: 'central'));
    for (final item in _subs) {
      await env.db.insert('portal_subscriptions', {
        'subscription_id': (item['self'] as Map)['id'],
        'username': item['username'],
        'raw_json': jsonEncode(item),
        'synced_at': '2026-01-10T09:00:00Z',
      });
    }
    server = MilanoApiServer(
      db: env.db,
      portalAuthenticator: _Portal(),
      random: Random(11),
      extraRoutes: centralDomainRoutes(env.db),
    );
    await server.start();
    a = await device();
    b = await device();
  });

  tearDown(() async {
    AppState.centralAdopted = false;
    FinRange.closedCycles = const [];
    await server.close();
    await env.tearDown();
  });

  // أرقام الدورة المفتوحة كما تعرضها الشاشات (الدورة، واليوم/الشهر داخلها).
  Map<String, double> open(AppState s) {
    final cycle = s.finance.summarize(FinRange.cycle());
    final month = s.finance.summarize(FinRange.inOpenCycle(FinRange.month()));
    final today = s.finance.summarize(FinRange.inOpenCycle(FinRange.today()));
    return {
      'expenses': cycle.expenses,
      'funding': cycle.portalFunding,
      'collected': cycle.collected,
      'monthExpenses': month.expenses,
      'monthFunding': month.portalFunding,
      'todayExpenses': today.expenses,
      'todayCollected': today.collected,
    };
  }

  Future<void> tick() => Future<void>.delayed(const Duration(milliseconds: 1200));

  test('دورة مالية كاملة: إقفال، تصفير الدورة الجديدة، أرشيف لا يُحذف، تطابق الأجهزة',
      () async {
    // ── الدورة الأولى ──
    await a.addPayment('S1', 3000, opId: 'p1', expectedDebt: 15000);
    await a.addExpense(category: 'نقل', amount: 7000, opId: 'e1');
    await a.addExpense(
        category: portalFundingCategory,
        amount: 22000,
        fundingAccount: FinanceAccount.zainCash,
        opId: 'f1');
    Future<Map<String, dynamic>> serverSummary() async {
      final store = MemorySessionStore();
      final c = CentralApiClient(
          config: CentralApiConfig([server.baseUri]), tokens: store);
      await CentralRepositories(client: c, store: store)
          .session
          .login(username: 'a', password: 'b', deviceName: 'مراقب');
      final res = await c.get('/api/v1/finance/summary');
      return (res['data'] ?? res) as Map<String, dynamic>;
    }
    expect((await serverSummary())['expenses'], 7000);
    final before = open(a);
    expect(before['expenses'], 7000);
    expect(before['funding'], 22000);
    expect(before['collected'], greaterThan(0));
    expect(before['monthExpenses'], 7000, reason: 'قبل الإقفال الشهر يضم الدورة');
    final debtBefore = a.debtFor('S1', username: 'first');
    final subsBefore = a.subs.length;
    final txRows = (await env.db.query('transactions')).length;

    await tick();
    final due = a.ownerSummary.totalDue;
    await a.closeCycle(ownerDue: due, ownerPaid: 0, opId: 'close-1');
    await tick();

    // ── بعد الإقفال: الدورة الجديدة بإجماليات صفرية، والسجلات التاريخية باقية ──
    final after = open(a);
    for (final entry in after.entries) {
      expect(entry.value, 0, reason: 'بعد الإقفال ${entry.key} يجب أن يكون صفراً');
    }
    expect(a.closedPeriods, hasLength(1));
    final archived = a.closedPeriods.single;
    expect(archived['expenses'], 7000);
    expect(archived['portalFunding'], 22000);
    expect((await env.db.query('transactions')).length, txRows,
        reason: 'الإقفال لا يحذف عمليات');
    expect(a.debtFor('S1', username: 'first'), debtBefore,
        reason: 'الديون تُحمل للدورة الجديدة');
    expect(a.subs.length, subsBefore);
    final srvAfter = await serverSummary();
    expect(srvAfter['expenses'], 0, reason: 'ملخص السيرفر الافتراضي = الدورة المفتوحة');
    expect(
        (srvAfter['fundingByAccount'] as Map).values.fold<num>(0, (a, b) => a + (b as num)),
        0);
    // الأرشيف الكامل ما زال يرى المعاملات القديمة (سجل تاريخي).
    final all = a.finance.summarize(FinRange.all);
    expect(all.expenses, 7000);
    expect(all.portalFunding, 22000);
    // الدورة المقفولة نفسها تعرض أرقامها.
    final closedRange = FinRange.allCycles().first;
    expect(a.finance.summarize(closedRange).expenses, 7000);
    expect(a.finance.summarize(closedRange).portalFunding, 22000);

    // لا تكرار إقفال: بلا عمليات جديدة لا إقفال (إعادة الطلب نفسه مغطاة في cycle_api_test).
    await expectLater(a.closeCycle(ownerDue: 0, ownerPaid: 0, opId: 'close-2'),
        throwsA(isA<StateError>()));
    expect(a.closedPeriods, hasLength(1));

    // ── الدورة الثانية: معاملات جديدة فقط تُحسب ──
    await a.addExpense(category: 'كهرباء', amount: 1500, opId: 'e2');
    await a.addExpense(
        category: portalFundingCategory,
        amount: 5000,
        fundingAccount: FinanceAccount.cash,
        opId: 'f2');
    await a.addPayment('S5', 1000, opId: 'p2');
    final second = open(a);
    expect(second['expenses'], 1500, reason: 'مصروفات الدورة القديمة لا تدخل');
    expect(second['funding'], 5000, reason: 'تعبئة الدورة القديمة لا تدخل');
    expect(second['monthExpenses'], 1500);
    expect(second['monthFunding'], 5000);
    expect(second['todayExpenses'], 1500);
    expect(second['collected'], greaterThan(0));
    // الأرشيف لم يتغير.
    expect(a.closedPeriods.single['expenses'], 7000);
    expect(a.closedPeriods.single['portalFunding'], 22000);
    expect(a.finance.summarize(FinRange.all).expenses, 8500);

    // ── جهاز ثانٍ يقرأ من السيرفر: نفس النتائج حرفياً ──
    await b.refreshCentral(force: true);
    expect(open(b), open(a));
    expect(b.closedPeriods, hasLength(1));
    expect(b.closedPeriods.single['expenses'], archived['expenses']);
    expect(b.closedPeriods.single['portalFunding'], archived['portalFunding']);
    expect(b.finance.summarize(FinRange.all).expenses, 8500);
    expect(b.debtFor('S1', username: 'first'), a.debtFor('S1', username: 'first'));

    // ── إقفال ثانٍ ثم الأرشيف يضم الدورتين ──
    await tick();
    await a.closeCycle(ownerDue: a.ownerSummary.totalDue, ownerPaid: 0, opId: 'close-3');
    await tick();
    expect(a.closedPeriods, hasLength(2));
    expect(open(a).values.every((v) => v == 0), isTrue);
    expect(a.closedPeriods.map((p) => p['expenses']).toList()..sort(), [1500, 7000]);
    expect((await env.db.query('transactions')).length, greaterThan(txRows));
    await b.refreshCentral(force: true);
    expect(b.closedPeriods, hasLength(2));
    expect(open(b).values.every((v) => v == 0), isTrue);
  }, timeout: const Timeout(Duration(minutes: 3)));
}

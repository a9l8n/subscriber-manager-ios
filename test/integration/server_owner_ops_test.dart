// حساب المالك والرصيد الدائن ووعود التسديد على السيرفر مقابل التطبيق
// (بيانات اصطناعية).
@Tags(['integration'])
library;

import 'dart:convert';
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
import 'package:wakeel_app/server/permissions.dart';
import 'package:wakeel_app/server/reminder_generator.dart';
import 'package:wakeel_app/services/app_state.dart';
import 'package:wakeel_app/services/central/central_api_client.dart';
import 'package:wakeel_app/services/central/central_session.dart';
import 'package:wakeel_app/services/central/finance_api.dart';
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
  var names = 0;

  setUp(() async {
    env = RelationalEnv();
    await env.setUp();
    app = AppState.forTest(
      api: FtthApi(client: MockClient((_) async => http.Response('{}', 404))),
      dbName: 'owner_${DateTime.now().microsecondsSinceEpoch}_${names++}.db',
    );
    app.notifier = (id, title, body, {String payload = ''}) async {};
    await app.loadLocal();
    await app.importBackup({
      'version': 1,
      'customers': [
        {
          'id': 'C1',
          'portalSubscriptionId': 'S1',
          'name': 'أول',
          'phone': '07700000001',
          'openingDebt': 6000,
          'ledgerV': 1,
        },
        {'id': 'C2', 'name': 'دائن', 'openingDebt': -4000, 'ledgerV': 1},
      ],
      'transactions': <Map<String, dynamic>>[],
      'closedPeriods': <Map<String, dynamic>>[],
      'settings': <String, dynamic>{},
    }, merge: false);
  });

  tearDown(() async {
    await server.close();
    await env.tearDown();
  });

  /// ينقل حالة التطبيق الحالية إلى قاعدة السيرفر ويشغّله.
  Future<void> serve() async {
    await env.db.transaction((txn) => const RelationalStateWriter()
        .write(txn, app.exportBackup(), sourceFingerprint: 'owner'));
    server = MilanoApiServer(
      db: env.db,
      portalAuthenticator: _Portal(),
      random: Random(5),
      extraRoutes: centralDomainRoutes(env.db),
    );
    await server.start();
    final store = MemorySessionStore();
    final client = CentralApiClient(
        config: CentralApiConfig([server.baseUri]), tokens: store);
    final session = await CentralSessionService(client: client, store: store)
        .login(username: 'a', password: 'b', deviceName: 'اختبار');
    expect(session.permissions, Permission.all);
    api = FinanceApi(client);
  }

  Future<double> due() async => (await UnitOfWork(env.db)
          .run((txn) => FinancialWriteSession(txn).ownerSummary()))
      .totalDue;

  test('دين المالك بعد إقفال دورته يطابق التطبيق ولا يسمح بدفع المقفول',
      () async {
    await app.addOwnerEntry(
        kind: 'capitalIn', amount: 100000, date: '2026-01-05', opId: 'o1');
    await app.addOwnerEntry(
        kind: 'withdrawal', amount: 30000, date: '2026-01-06', opId: 'o2');
    await app.resetOwnerFinance('reset-1',
        revision: app.financeResetRevision,
        closeOwnerCycle: true,
        carryCapital: true);
    await app.addOwnerEntry(
        kind: 'capitalIn', amount: 5000, date: '2026-01-07', opId: 'o3');
    await serve();

    expect(await due(), app.ownerSummary.totalDue);
    expect(await due(), 105000);
    final owner = await api.owner();
    expect((owner['summary'] as Map)['totalDue'], 105000);
  });

  test('إلغاء حركة مالك يبقيها ويحفظ ملاحظتها، ولا يتكرر', () async {
    await app.addOwnerEntry(
        kind: 'capitalIn',
        amount: 40000,
        date: '2026-01-05',
        note: 'دفعة أولى',
        opId: 'o1');
    await serve();

    await api.voidOwnerEntry('o1', 'سُجلت خطأ', idempotencyKey: 'v1');
    await api.voidOwnerEntry('o1', 'سُجلت خطأ', idempotencyKey: 'v1');
    await app.voidOwnerEntry('o1', 'سُجلت خطأ');

    expect(await due(), app.ownerSummary.totalDue);
    final row = (await env.db.query('owner_entries')).single;
    expect(row['note'], 'دفعة أولى');
    final reasons = jsonEncode(await env.db.query('audit_corrections'));
    expect(reasons, contains('سُجلت خطأ'));
    await expectLater(
        api.voidOwnerEntry('o1', 'مرة ثانية', idempotencyKey: 'v2'),
        throwsA(isA<CentralApiException>()));
  });

  test('تسوية الرصيد الدائن بحدّه فقط', () async {
    await serve();

    await expectLater(api.settleCredit('C2', 5000, idempotencyKey: 's0'),
        throwsA(isA<CentralApiException>()));
    await api.settleCredit('C2', 4000, idempotencyKey: 's1');
    await api.settleCredit('C2', 4000, idempotencyKey: 's1');
    await app.settleCreditCustomer('C2', 4000);

    final balance = await UnitOfWork(env.db)
        .run((txn) => FinancialWriteSession(txn).customerBalance('C2'));
    expect(balance, 0);
    expect(app.debtForCustomer(
        app.customers.firstWhere((c) => c['id'] == 'C2')), 0);
    expect(await env.db.query('transactions'), hasLength(1));
  });

  test('وعد التسديد يصل إلى مولّد التذكيرات ويُلغى بسداد الدين', () async {
    await serve();
    await env.db.insert('portal_subscriptions',
        {'subscription_id': 'S1', 'username': 'first', 'raw_json': '{}'});

    await api.setPromise('S1', '2026-12-20', name: 'أول', idempotencyKey: 'a');
    final facts = await ReminderGenerator(db: env.db, clock: () => DateTime.now().toUtc()).facts(withDebt: true);
    // ظهر يوم الوعد بتوقيت بغداد.
    expect(facts.single.promiseAt, DateTime.utc(2026, 12, 20, 9));
    await expectLater(api.setPromise('S1', '2026-13-01', idempotencyKey: 'b'),
        throwsA(isA<CentralApiException>()));

    await api.payment(
        {'subscriberId': 'S1', 'amount': 2000}, idempotencyKey: 'p1');
    expect((await api.promises())['items'], hasLength(1));
    await api.payment(
        {'subscriberId': 'S1', 'amount': 4000}, idempotencyKey: 'p2');
    expect((await api.promises())['items'], isEmpty);
  });
}

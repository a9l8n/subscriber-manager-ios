@Tags(['integration'])
library;

import 'dart:convert';
import 'dart:io';
import 'dart:math';

import 'package:flutter_test/flutter_test.dart';
import 'package:wakeel_app/data/finance/financial_dashboard.dart';
import 'package:wakeel_app/data/inventory/inventory_service.dart';
import 'package:wakeel_app/server/agent_identity.dart';
import 'package:wakeel_app/server/api_server.dart';
import 'package:wakeel_app/server/domain/domain_routes.dart';
import 'package:wakeel_app/server/wa_dispatcher.dart';
import 'package:wakeel_app/server/wa_gateway.dart';
import 'package:wakeel_app/services/messaging/gateway_models.dart';

import '../support/financial_fixtures.dart';
import '../support/relational_env.dart';

class _FakeGateway implements WaGateway {
  final List<OutgoingMessage> sent = [];
  Object? error;

  @override
  Future<WaGatewayAck> enqueue(OutgoingMessage message) async {
    final failure = error;
    if (failure != null) throw failure;
    sent.add(message);
    return WaGatewayAck(
      idempotencyKey: message.idempotencyKey,
      duplicate: false,
      status: 'scheduled',
      gatewayId: 'gw_${sent.length}',
    );
  }

  @override
  Future<WaGatewayPage> queryMessages({String? since, int limit = 200}) async =>
      const WaGatewayPage([], null);
}

class _FakePortal implements PortalAuthenticator {
  final Map<String, String> users = {'agent': 'portal-pass'};
  AgentIdentity identity = const AgentIdentity(
    portalAccountId: 'P-100',
    agentName: 'مكتب الوكيل الحقيقي',
    partnerId: '42',
  );

  @override
  Future<AgentIdentity> authenticate({
    required String username,
    required String password,
  }) async {
    if (users[username] != password) {
      throw const PortalAuthException('اسم المستخدم أو كلمة المرور غير صحيحة');
    }
    return identity;
  }
}

class _Res {
  _Res(this.status, this.text);

  final int status;
  final String text;

  Map<String, dynamic> get json => jsonDecode(text) as Map<String, dynamic>;
  Map<String, dynamic>? get data => json['data'] as Map<String, dynamic>?;
  Map<String, dynamic>? get error => json['error'] as Map<String, dynamic>?;
}

class _Client {
  _Client(this.base);

  final Uri base;
  final HttpClient _http = HttpClient();

  Future<_Res> send(
    String method,
    String path, {
    Object? body,
    Map<String, String> headers = const {},
  }) async {
    final request = await _http.openUrl(method, base.resolve(path));
    headers.forEach(request.headers.set);
    if (body != null) {
      request.headers.contentType = ContentType.json;
      request.write(jsonEncode(body));
    }
    final response = await request.close();
    return _Res(response.statusCode, await utf8.decoder.bind(response).join());
  }

  Future<_Res> get(String path, {String? token}) => send('GET', path,
      headers: {if (token != null) 'authorization': 'Bearer $token'});

  Future<_Res> post(String path,
          {Object? body, String? token, String? idempotencyKey}) =>
      send('POST', path, body: body, headers: {
        if (token != null) 'authorization': 'Bearer $token',
        if (idempotencyKey != null) 'idempotency-key': idempotencyKey,
      });

  Future<_Res> put(String path,
          {Object? body, String? token, String? idempotencyKey}) =>
      send('PUT', path, body: body, headers: {
        if (token != null) 'authorization': 'Bearer $token',
        if (idempotencyKey != null) 'idempotency-key': idempotencyKey,
      });

  Future<_Res> patch(String path,
          {Object? body, String? token, String? idempotencyKey}) =>
      send('PATCH', path, body: body, headers: {
        if (token != null) 'authorization': 'Bearer $token',
        if (idempotencyKey != null) 'idempotency-key': idempotencyKey,
      });

  void close() => _http.close(force: true);
}

void main() {
  late RelationalEnv env;
  late MilanoApiServer server;
  late _Client client;
  late DateTime now;
  late _FakeGateway gateway;
  late WaDispatcher dispatcher;

  setUp(() async {
    env = RelationalEnv();
    await env.setUp();
    now = DateTime.utc(2026, 1, 10, 12);
    gateway = _FakeGateway();
    dispatcher = WaDispatcher(
      db: env.db,
      clock: () => now,
      gateway: gateway,
      interval: const Duration(hours: 1),
    );
    server = MilanoApiServer(
      db: env.db,
      portalAuthenticator: _FakePortal(),
      clock: () => now,
      random: Random(7),
      extraRoutes: centralDomainRoutes(env.db,
          clock: () => now, gateway: gateway, dispatcher: dispatcher),
    );
    await server.start();
    client = _Client(server.baseUri);
  });

  tearDown(() async {
    client.close();
    await dispatcher.stop();
    await server.close();
    await env.tearDown();
  });

  Future<void> seed(String name) => env.seed(financialFixtures[name]!());

  Future<String> login() async {
    final res = await client.post('/api/v1/auth/login', body: {
      'username': 'agent',
      'password': 'portal-pass',
      'deviceName': 'حاسبة المحل',
      'platform': 'windows',
    });
    expect(res.status, 200, reason: res.text);
    return res.data!['token'] as String;
  }

  Future<String> pairViewer(String ownerToken) async {
    final code = await client.post('/api/v1/devices/pairing-code',
        token: ownerToken, body: {'role': 'viewer'});
    expect(code.status, 200, reason: code.text);
    final paired = await client.post('/api/v1/auth/pair', body: {
      'code': code.data!['code'],
      'deviceName': 'جهاز مشاهدة',
      'platform': 'test',
    });
    expect(paired.status, 200, reason: paired.text);
    return paired.data!['token'] as String;
  }

  Future<int> countRows(String sql, [List<Object?> args = const []]) async {
    final rows = await env.db.rawQuery(sql, args);
    return ((rows.first.values.first as num?) ?? 0).toInt();
  }

  group('المشتركون عبر الـAPI', () {
    test('قائمة وبحث عربي وترقيم حتمي', () async {
      await seed('local_ledger');
      final token = await login();

      final page =
          await client.get('/api/v1/subscribers?limit=2', token: token);
      expect(page.status, 200, reason: page.text);
      expect(page.data!['total'], 3);
      expect(page.data!['limit'], 2);
      expect((page.data!['items'] as List).length, 2);
      expect(((page.data!['items'] as List).first as Map)['id'], 'C1');

      final second = await client.get('/api/v1/subscribers?limit=2&offset=2',
          token: token);
      expect((second.data!['items'] as List).length, 1);
      expect(((second.data!['items'] as List).first as Map)['id'], 'C3');

      final byName = await client.get(
          '/api/v1/subscribers?q=${Uri.encodeQueryComponent('مشترك تجريبي 2')}',
          token: token);
      expect(byName.data!['total'], 1);
      expect(((byName.data!['items'] as List).first as Map)['id'], 'C2');

      final byUser =
          await client.get('/api/v1/subscribers?q=sub1', token: token);
      expect(byUser.data!['total'], 1);

      // '%' حرف بحث حرفي لا وعاء LIKE.
      final literal =
          await client.get('/api/v1/subscribers?q=%25', token: token);
      expect(literal.data!['total'], 0);

      final unauthorized = await client.get('/api/v1/subscribers');
      expect(unauthorized.status, 401);
    });

    test('ملف المشترك: البوابة والإيقاف وترحيل الدين كما هي بلا دمج', () async {
      await seed('local_ledger');
      await env.db.insert('portal_subscriptions', {
        'subscription_id': 'S1',
        'customer_id': 'P-1',
        'username': 'sub1',
        'status': 'Active',
        'expires_at': '2026-02-01T00:00:00.000Z',
        'has_active_session': 1,
        'plan_name': 'Basic',
        'raw_json': '{}',
        'synced_at': '2026-01-10T00:00:00.000Z',
      });
      await env.db.insert('suspended_subscriptions', {
        'subscription_id': 'S1',
        'suspended_at': '2026-01-09T00:00:00.000Z',
        'source': 'test',
      });
      await env.db
          .insert('debt_mirror', {'subscription_id': 'S1', 'amount': 12000});
      await env.db
          .insert('debt_mirror', {'subscription_id': 'C1', 'amount': 3000});
      final token = await login();

      final res = await client.get('/api/v1/subscribers/C1', token: token);
      expect(res.status, 200, reason: res.text);
      final subscriber = res.data!['subscriber'] as Map;
      expect(subscriber['portalSubscriptionId'], 'S1');
      expect((res.data!['portal'] as Map)['status'], 'Active');
      expect((res.data!['suspended'] as Map)['source'], 'test');
      final mirrors = (res.data!['debtMirror'] as List).cast<Map>();
      expect(mirrors.length, 2, reason: 'صفان لا يُدمجان في رقم واحد');
      expect(
        {for (final m in mirrors) m['subscriptionId']: m['amount']},
        {'C1': 3000, 'S1': 12000},
      );

      final missing =
          await client.get('/api/v1/subscribers/nope', token: token);
      expect(missing.status, 404);
    });

    test('إنشاء وتعديل مشترك بقفل إصدار', () async {
      final token = await login();
      final create = await client.post('/api/v1/subscribers',
          token: token,
          idempotencyKey: 'sub-1',
          body: {'name': 'مشترك جديد', 'phone': '0770'});
      expect(create.status, 201, reason: create.text);
      final id = create.data!['id'] as String;

      final replay = await client.post('/api/v1/subscribers',
          token: token,
          idempotencyKey: 'sub-1',
          body: {'name': 'مشترك جديد', 'phone': '0770'});
      expect(replay.status, 201);
      expect(replay.data!['id'], id);

      final duplicate = await client.post('/api/v1/subscribers',
          token: token,
          idempotencyKey: 'sub-2',
          body: {'id': id, 'name': 'مكرر'});
      expect(duplicate.status, 409);

      final patch = await client.patch('/api/v1/subscribers/$id',
          token: token,
          idempotencyKey: 'patch-1',
          body: {'expectedRevision': 0, 'name': 'اسم محدث'});
      expect(patch.status, 200, reason: patch.text);
      expect(patch.data!['revision'], 1);

      final stale = await client.patch('/api/v1/subscribers/$id',
          token: token,
          idempotencyKey: 'patch-2',
          body: {'expectedRevision': 0, 'name': 'قديم'});
      expect(stale.status, 409);
      expect(stale.error!['code'], 'stale_write');

      final forbidden = await client.patch('/api/v1/subscribers/$id',
          token: token,
          idempotencyKey: 'patch-3',
          body: {'expectedRevision': 1, 'raw_json': '{}'});
      expect(forbidden.status, 400);
    });

    test('حركات المشترك من السجل بالترتيب العكسي وبلا raw JSON', () async {
      await seed('local_ledger');
      final token = await login();

      final res = await client.get('/api/v1/subscribers/C1/operations?limit=2',
          token: token);
      expect(res.status, 200, reason: res.text);
      expect(res.data!['total'], 3);
      final items = (res.data!['items'] as List).cast<Map>();
      expect(items.length, 2);
      expect(items.first['id'], 'T3');
      expect(items.every((item) => item['subscriberId'] == 'C1'), isTrue);
      expect(items.first.containsKey('rawJson'), isFalse);
      expect(items.first['amount'], isNotNull);
    });
  });

  group('المالية عبر الـAPI', () {
    test('الملخص من نفس المحرك مع كل القيم المشتقة', () async {
      await seed('local_ledger');
      final token = await login();

      final res = await client.get('/api/v1/finance/summary?month=2026-01',
          token: token);
      expect(res.status, 200, reason: res.text);
      final engine = await FinancialDashboard(env.db).monthSummary('2026-01');
      expect(res.data!['month'], '2026-01');
      expect(res.data!['payments'], engine.payments);
      expect(res.data!['newCharges'], engine.newCharges);
      final derived = res.data!['derived'] as Map;
      expect(derived['cashBoxFlow'], engine.cashBoxFlow);
      expect(derived['subscriptionNetFlow'], engine.subscriptionNetFlow);
      expect(derived['netProfitAccrual'], engine.netProfitAccrual);
      expect(res.data!['fundingByAccount'], isA<Map>());

      final bad = await client.get('/api/v1/finance/summary?month=2026-13',
          token: token);
      expect(bad.status, 400);
      final badFormat =
          await client.get('/api/v1/finance/summary?month=x', token: token);
      expect(badFormat.status, 400);
    });

    test('الديون تُعرض صفوف ترحيل كما هي مع ربط المشترك إن وُجد', () async {
      await seed('portal_only');
      final token = await login();

      final res =
          await client.get('/api/v1/finance/debts?limit=1', token: token);
      expect(res.status, 200, reason: res.text);
      expect(res.data!['total'], 2);
      final items = (res.data!['items'] as List).cast<Map>();
      expect(items.length, 1);
      expect(items.first['subscriptionId'], 'S1');
      expect(items.first['amount'], 20000);

      final all = await client.get('/api/v1/finance/debts', token: token);
      final second = (all.data!['items'] as List)[1] as Map;
      expect(second['subscriptionId'], 'S2');
      expect(second['amount'], 10000);
    });

    test('دفتر المالك لفئة المالك فقط ويحافظ على القيم المخزنة', () async {
      await seed('owner_and_intents');
      final ownerToken = await login();

      final res = await client.get('/api/v1/finance/owner', token: ownerToken);
      expect(res.status, 200, reason: res.text);
      expect(res.data!['total'], 5);
      final entries = (res.data!['entries'] as List).cast<Map>();
      expect(entries.map((e) => e['id']), contains('O5'));
      final voided = entries.firstWhere((e) => e['id'] == 'O5');
      expect(voided['voided'], true);

      final viewerToken = await pairViewer(ownerToken);
      final forbidden =
          await client.get('/api/v1/finance/owner', token: viewerToken);
      expect(forbidden.status, 403);
    });

    test('تسديد عبر الـAPI: معرّف مشتق وتكرار آمن وتحقق الدين', () async {
      await seed('local_ledger');
      final token = await login();

      final first = await client.post('/api/v1/finance/payments',
          token: token,
          idempotencyKey: 'pay-1',
          body: {
            'subscriberId': 'C1',
            'amount': 5000,
            'expectedDebt': 20000,
          });
      expect(first.status, 200, reason: first.text);
      expect(first.data!['state'], 'committed');
      final opId = first.data!['operationId'] as String;
      expect(opId, startsWith('op1_api_'));
      expect((first.data!['result'] as Map)['balanceAfter'], 15000);

      final replay = await client.post('/api/v1/finance/payments',
          token: token,
          idempotencyKey: 'pay-1',
          body: {
            'subscriberId': 'C1',
            'amount': 5000,
            'expectedDebt': 20000,
          });
      expect(replay.status, 200, reason: replay.text);
      expect(replay.data!['operationId'], opId);
      expect(
          await countRows(
              'SELECT COUNT(*) AS n FROM transactions WHERE op_id = ?', [opId]),
          1);

      final conflict = await client.post('/api/v1/finance/payments',
          token: token,
          idempotencyKey: 'pay-1',
          body: {'subscriberId': 'C1', 'amount': 6000});
      expect(conflict.status, 409);
      expect((conflict.error!['code']), 'idempotency_conflict');

      final stale = await client.post('/api/v1/finance/payments',
          token: token,
          idempotencyKey: 'pay-2',
          body: {
            'subscriberId': 'C1',
            'amount': 1000,
            'expectedDebt': 20000,
          });
      expect(stale.status, 409);
      expect((stale.error!['code']), 'stale_balance');

      final zero = await client.post('/api/v1/finance/payments',
          token: token,
          idempotencyKey: 'pay-3',
          body: {'subscriberId': 'C1', 'amount': 0});
      expect(zero.status, 400);

      final noKey = await client.post('/api/v1/finance/payments',
          token: token, body: {'subscriberId': 'C1', 'amount': 100});
      expect(noKey.status, 400);

      final clientOp = await client.post('/api/v1/finance/payments',
          token: token,
          idempotencyKey: 'pay-4',
          body: {
            'subscriberId': 'C1',
            'amount': 100,
            'operationId': 'op1_handmade',
          });
      expect(clientOp.status, 400);
    });

    test('استحقاق عبر الـAPI يزيد الدين ويُحفظ بمعرّف العملية', () async {
      await seed('local_ledger');
      final token = await login();

      final res = await client.post('/api/v1/finance/charges',
          token: token,
          idempotencyKey: 'charge-1',
          body: {
            'subscriberId': 'C1',
            'amount': 1000,
            'expectedDebt': 20000,
            'note': 'استحقاق تجريبي',
          });
      expect(res.status, 200, reason: res.text);
      expect((res.data!['result'] as Map)['balanceAfter'], 21000);
      final opId = res.data!['operationId'] as String;
      expect(
          await countRows(
              'SELECT COUNT(*) AS n FROM debt_operations WHERE op_key = ?',
              [opId]),
          1);
    });

    test('دور المشاهد: قراءة مسموحة وكتابة ممنوعة', () async {
      await seed('local_ledger');
      final ownerToken = await login();
      final viewerToken = await pairViewer(ownerToken);

      final read = await client.get('/api/v1/subscribers', token: viewerToken);
      expect(read.status, 200);
      final write = await client.post('/api/v1/finance/payments',
          token: viewerToken,
          idempotencyKey: 'viewer-1',
          body: {'subscriberId': 'C1', 'amount': 100});
      expect(write.status, 403);
    });
  });

  group('توسيع مسارات المالية', () {
    test('صفحة الحركات العامة بالمرشحات والترقيم', () async {
      await seed('local_ledger');
      final token = await login();

      final all =
          await client.get('/api/v1/finance/operations?limit=2', token: token);
      expect(all.status, 200, reason: all.text);
      expect(all.data!['total'], 5);
      expect((all.data!['items'] as List).length, 2);

      final income = await client.get('/api/v1/finance/operations?kind=payment',
          token: token);
      expect(income.data!['total'], 3);
      expect(
          (income.data!['items'] as List)
              .every((item) => (item as Map)['kind'] == 'payment'),
          isTrue);

      final forSubscriber = await client
          .get('/api/v1/finance/operations?subscriberId=C1', token: token);
      expect(forSubscriber.data!['total'], 3);

      final badSource = await client
          .get('/api/v1/finance/operations?source=cloud', token: token);
      expect(badSource.status, 400);
    });

    test('مصروف عبر الـAPI يُسجَّل في السجل بنوعه وحسابه', () async {
      await seed('local_ledger');
      final token = await login();

      final res = await client.post('/api/v1/finance/expenses',
          token: token,
          idempotencyKey: 'exp-1',
          body: {
            'amount': 2000,
            'category': 'إيجار',
            'note': 'إيجار شهري',
            'fundingAccount': 'cash',
          });
      expect(res.status, 200, reason: res.text);
      final opId = res.data!['operationId'] as String;
      final rows = await env.db.rawQuery(
          'SELECT kind, funding_account FROM transactions WHERE op_id = ?',
          [opId]);
      expect(rows.length, 1);
      expect(rows.first['kind'], 'expense');

      final invalidAccount = await client.post('/api/v1/finance/expenses',
          token: token,
          idempotencyKey: 'exp-2',
          body: {
            'amount': 100,
            'category': 'إيجار',
            'fundingAccount': 'gold',
          });
      expect(invalidAccount.status, 400);
    });

    test('تفعيل عبر الـAPI يكتب الاستحقاق والقبض بمعرّفين مشتقين', () async {
      await seed('local_ledger');
      final token = await login();

      final res = await client.post('/api/v1/finance/activations',
          token: token,
          idempotencyKey: 'act-1',
          body: {'subscriptionId': 'S1', 'amount': 35000, 'paid': true});
      expect(res.status, 200, reason: res.text);
      final opId = res.data!['operationId'] as String;
      final rows = await env.db.rawQuery(
          'SELECT op_id FROM transactions WHERE op_id LIKE ? ORDER BY op_id',
          ['$opId%']);
      expect(rows.length, 2);
      expect(rows.map((row) => '${row['op_id']}'),
          containsAll(['$opId|charge', '$opId|pay']));

      final missingPaid = await client.post('/api/v1/finance/activations',
          token: token,
          idempotencyKey: 'act-2',
          body: {'subscriptionId': 'S1', 'amount': 35000});
      expect(missingPaid.status, 400);
    });

    test('راجع الشركة: شهر صالح مطلوب ويُسجَّل بالشهر', () async {
      await seed('local_ledger');
      final token = await login();

      final res = await client.post('/api/v1/finance/rebates',
          token: token,
          idempotencyKey: 'reb-1',
          body: {'amount': 5000, 'forMonth': '2026-01'});
      expect(res.status, 200, reason: res.text);
      final opId = res.data!['operationId'] as String;
      final rows = await env.db.rawQuery(
          'SELECT rebate_month FROM transactions WHERE op_id = ?', [opId]);
      expect(rows.first['rebate_month'], '2026-01');

      final bad = await client.post('/api/v1/finance/rebates',
          token: token,
          idempotencyKey: 'reb-2',
          body: {'amount': 5000, 'forMonth': '01-2026'});
      expect(bad.status, 400);
    });

    test('دفتر المالك كتابةً: حركة ثم تسديد كامل، ولا تسديد بلا مستحق',
        () async {
      await seed('owner_and_intents');
      final token = await login();

      final entry = await client.post('/api/v1/finance/owner-entries',
          token: token,
          idempotencyKey: 'owner-1',
          body: {
            'kind': 'capitalIn',
            'amount': 10000,
            'date': '2026-01-15',
            'note': 'إيداع مالك',
          });
      expect(entry.status, 200, reason: entry.text);
      expect(
          await countRows(
              'SELECT COUNT(*) AS n FROM owner_entries WHERE id = ?',
              [entry.data!['operationId']]),
          1);

      final invalidKind = await client.post('/api/v1/finance/owner-entries',
          token: token,
          idempotencyKey: 'owner-2',
          body: {'kind': 'nope', 'amount': 1000, 'date': '2026-01-15'});
      expect(invalidKind.status, 400);

      final settle = await client.post('/api/v1/finance/owner-settlements',
          token: token,
          idempotencyKey: 'owner-3',
          body: {'full': true, 'note': 'تسوية كاملة تجريبية'});
      expect(settle.status, 200, reason: settle.text);
      expect((settle.data!['result'] as Map)['remainingDue'], 0);

      final again = await client.post('/api/v1/finance/owner-settlements',
          token: token, idempotencyKey: 'owner-4', body: {'full': true});
      expect(again.status, 409, reason: 'لا مستحق بعد التسوية الكاملة');
    });

    test('تحصيل الدين المؤرشف يستخدم لقطة التخصيص ويحفظ مرجع الدورة', () async {
      await env.seed({
        'version': 1,
        'customers': [
          {
            'id': 'C1',
            'portalSubscriptionId': 'S1',
            'username': 'sub1',
            'ledgerV': 1,
          }
        ],
        'transactions': [
          {
            'id': 'CH1',
            'type': 'charge',
            'amount': 20000,
            'opId': 'ch-1',
            'customerId': 'C1',
            'createdAt': '2025-12-10T10:00:00+03:00',
          },
          {
            'id': 'PAY1',
            'type': 'income',
            'amount': 5000,
            'opId': 'pay-1',
            'customerId': 'C1',
            'createdAt': '2026-01-10T10:00:00+03:00',
          },
        ],
        'closedPeriods': [
          {
            'id': 'cycle-x',
            'cycleFrom': '2026-01-01T00:00:00.000Z',
            'cycleTo': '2026-02-01T00:00:00.000Z',
            'closedAt': '2026-02-01T00:00:01.000Z',
            'debtors': [
              {'id': 'S1', 'name': 'مشترك تجريبي', 'debt': 20000},
            ],
          },
        ],
        'settings': {},
      });
      final token = await login();

      final res = await client.post('/api/v1/finance/archived-debt-collections',
          token: token,
          idempotencyKey: 'arch-1',
          body: {
            'subscriberId': 'S1',
            'amount': 5000,
            'archiveCycleId': '2026-01-01T00:00:00.000Z',
          });
      expect(res.status, 200, reason: res.text);
      final opId = res.data!['operationId'] as String;
      final rows = await env.db.rawQuery(
          'SELECT archive_cycle_id, archive_subject FROM transactions WHERE op_id = ?',
          [opId]);
      expect(rows.length, 1);
      expect(rows.first['archive_cycle_id'], '2026-01-01T00:00:00.000Z');
      expect(rows.first['archive_subject'], 'S1');

      final tooMuch = await client.post(
          '/api/v1/finance/archived-debt-collections',
          token: token,
          idempotencyKey: 'arch-2',
          body: {
            'subscriberId': 'S1',
            'amount': 999999,
            'archiveCycleId': '2026-01-01T00:00:00.000Z',
          });
      expect(tooMuch.status, 409, reason: tooMuch.text);
    });

    test('العكس التدقيقي يضيف قيداً تعويضياً ولا يحذف الأصل', () async {
      await seed('local_ledger');
      final token = await login();
      final target = await env.db
          .rawQuery("SELECT row_uid FROM transactions WHERE id = 'T2'");
      final rowUid = '${target.first['row_uid']}';
      final before = await countRows('SELECT COUNT(*) AS n FROM transactions');

      final res = await client.post('/api/v1/finance/reversals',
          token: token,
          idempotencyKey: 'rev-1',
          body: {'targetRowUid': rowUid, 'reason': 'اختبار عكس'});
      expect(res.status, 200, reason: res.text);
      expect((res.data!['result'] as Map)['targetRowUid'], rowUid);
      expect(await countRows('SELECT COUNT(*) AS n FROM transactions'),
          before + 1);
      final original = await env.db.rawQuery(
          'SELECT removed FROM transactions WHERE row_uid = ?', [rowUid]);
      expect(original.first['removed'], 0);

      final emptyReason = await client.post('/api/v1/finance/reversals',
          token: token,
          idempotencyKey: 'rev-2',
          body: {'targetRowUid': rowUid});
      expect(emptyReason.status, 400);
    });
  });

  group('الواتساب عبر الـAPI', () {
    test('الموافقة: افتراضي unknown، تغيير صريح، وتكرار آمن', () async {
      final token = await login();

      final initial =
          await client.get('/api/v1/messaging/consent/C1', token: token);
      expect(initial.status, 200);
      expect(initial.data!['status'], 'unknown');

      final put = await client.put('/api/v1/messaging/consent/C1',
          token: token,
          idempotencyKey: 'consent-1',
          body: {'status': 'optedIn'});
      expect(put.status, 200, reason: put.text);
      expect(put.data!['status'], 'optedIn');

      final replay = await client.put('/api/v1/messaging/consent/C1',
          token: token,
          idempotencyKey: 'consent-1',
          body: {'status': 'optedIn'});
      expect(replay.status, 200);
      expect(
          await countRows(
              'SELECT COUNT(*) AS n FROM wa_consent_history WHERE subscriber_id = ?',
              ['C1']),
          1);

      final second = await client.put('/api/v1/messaging/consent/C1',
          token: token,
          idempotencyKey: 'consent-2',
          body: {'status': 'optedOut'});
      expect(second.data!['status'], 'optedOut');
      expect(
          await countRows(
              'SELECT COUNT(*) AS n FROM wa_consent_history WHERE subscriber_id = ?',
              ['C1']),
          2);

      final invalid = await client.put('/api/v1/messaging/consent/C1',
          token: token, idempotencyKey: 'consent-3', body: {'status': 'maybe'});
      expect(invalid.status, 400);
    });

    test('الطابور: تصفية المعلّق، الترقيم، والتفاصيل بلا تسريب خام', () async {
      final token = await login();
      Future<void> row(String op, String status) => env.db.insert('wa_outbox', {
            'op_id': op,
            'kind': 'reminder',
            'payload_json': jsonEncode({'name': 'مشترك', 'to': '000'}),
            'status': status,
            'rejected': 0,
            'created_at': '2026-01-0${op.length}T00:00:00.000Z',
          });
      await row('a1', 'queued');
      await row('a2', 'held');
      await row('a3', 'sent');

      final pending =
          await client.get('/api/v1/messaging/outbox', token: token);
      expect(pending.data!['total'], 2);
      expect(pending.data!['pending'], true);
      final all = await client.get('/api/v1/messaging/outbox?pending=false',
          token: token);
      expect(all.data!['total'], 3);
      final page = await client.get(
          '/api/v1/messaging/outbox?pending=false&limit=1&offset=1',
          token: token);
      expect((page.data!['items'] as List).length, 1);

      final detail =
          await client.get('/api/v1/messaging/outbox/a1', token: token);
      expect(detail.status, 200);
      expect((detail.data!['payload'] as Map)['name'], 'مشترك');
      final missing =
          await client.get('/api/v1/messaging/outbox/zz', token: token);
      expect(missing.status, 404);
    });

    test('الإيقاف الطارئ وساعات الهدوء: حالة دائمة وتكرار لا يكتب مرتين',
        () async {
      final token = await login();

      final stop = await client.post('/api/v1/messaging/emergency-stop',
          token: token,
          idempotencyKey: 'stop-1',
          body: {'active': true, 'reason': 'اختبار'});
      expect(stop.status, 200, reason: stop.text);
      final stateAfterStop =
          (await client.get('/api/v1/messaging/state', token: token)).data!;
      final at = (stateAfterStop['emergencyStop'] as Map)['at'];

      now = now.add(const Duration(minutes: 5));
      final replay = await client.post('/api/v1/messaging/emergency-stop',
          token: token,
          idempotencyKey: 'stop-1',
          body: {'active': true, 'reason': 'اختبار'});
      expect(replay.status, 200);
      final replayedState =
          (await client.get('/api/v1/messaging/state', token: token)).data!;
      expect((replayedState['emergencyStop'] as Map)['at'], at,
          reason: 'إعادة الرد لا تعيد الكتابة');

      final quiet = await client.put('/api/v1/messaging/quiet-hours',
          token: token,
          idempotencyKey: 'quiet-1',
          body: {'enabled': true, 'start': 1320, 'end': 540});
      expect(quiet.status, 200, reason: quiet.text);
      expect(quiet.data!['start'], 1320);
      final state =
          (await client.get('/api/v1/messaging/state', token: token)).data!;
      expect((state['quietHours'] as Map)['end'], 540);

      final clear = await client.post('/api/v1/messaging/emergency-stop',
          token: token, idempotencyKey: 'stop-2', body: {'active': false});
      expect(clear.status, 200);
      final cleared =
          (await client.get('/api/v1/messaging/state', token: token)).data!;
      expect((cleared['emergencyStop'] as Map)['active'], false);
    });
  });

  group('الإعدادات عبر الـAPI', () {
    Future<void> putSetting(String key, Object? value, {int revision = 1}) =>
        env.db.insert('settings', {
          'key': key,
          'value_json': jsonEncode(value),
          'updated_at': '2026-01-10T00:00:00.000Z',
          'revision': revision,
        });

    Future<String> pairRole(String ownerToken, String role) async {
      final code = await client.post('/api/v1/devices/pairing-code',
          token: ownerToken, body: {'role': role});
      expect(code.status, 200, reason: code.text);
      final paired = await client.post('/api/v1/auth/pair', body: {
        'code': code.data!['code'],
        'deviceName': 'جهاز $role',
        'platform': 'test',
      });
      expect(paired.status, 200, reason: paired.text);
      return paired.data!['token'] as String;
    }

    test('التصنيف: الأسرار والداخلية لا تظهر، والحساسة محجوبة عن غير المالك',
        () async {
      await putSetting('themeMode', 'dark');
      await putSetting('ftthPartnerId', '42');
      await putSetting('ftthDeviceInfo', {'model': 'HG8245'});
      await putSetting('ownerLedger', []);
      await putSetting('portalPassword', 'super-secret-value');
      await putSetting('brandNewSetting', 'should-not-leak');

      final owner = await login();
      final ownerList = await client.get('/api/v1/settings', token: owner);
      expect(ownerList.status, 200, reason: ownerList.text);
      final ownerKeys = ((ownerList.data!['items'] as List).cast<Map>())
          .map((e) => '${e['key']}')
          .toSet();
      expect(ownerKeys,
          containsAll(['themeMode', 'ftthPartnerId', 'ftthDeviceInfo']));
      expect(ownerKeys, isNot(contains('ownerLedger')));
      expect(ownerKeys, isNot(contains('portalPassword')));
      expect(ownerKeys, isNot(contains('brandNewSetting')));
      expect(ownerList.text.contains('super-secret-value'), false);

      final viewer = await pairViewer(owner);
      final viewerList = await client.get('/api/v1/settings', token: viewer);
      expect(viewerList.status, 200, reason: viewerList.text);
      final viewerItems = (viewerList.data!['items'] as List).cast<Map>();
      final theme = viewerItems.firstWhere((e) => e['key'] == 'themeMode');
      expect(theme['value'], 'dark');
      final partner =
          viewerItems.firstWhere((e) => e['key'] == 'ftthPartnerId');
      expect(partner['redacted'], true);
      expect(partner.containsKey('value'), false);
      expect(viewerList.text.contains('42'), false,
          reason: 'قيمة المفتاح الحساس لا تظهر للمشاهد');

      final themeSingle =
          await client.get('/api/v1/settings/themeMode', token: viewer);
      expect(themeSingle.status, 200);
      expect(themeSingle.data!['value'], 'dark');

      final partnerSingle =
          await client.get('/api/v1/settings/ftthPartnerId', token: viewer);
      expect(partnerSingle.status, 403);
      final secretSingle =
          await client.get('/api/v1/settings/portalPassword', token: viewer);
      expect(secretSingle.status, 404);
      final internalSingle =
          await client.get('/api/v1/settings/ownerLedger', token: viewer);
      expect(internalSingle.status, 404);
      final unknownSingle =
          await client.get('/api/v1/settings/brandNewSetting', token: viewer);
      expect(unknownSingle.status, 404);
    });

    test(
        'الكتابة بقفل إصدار: تكرار آمن، رفض القديم، صلاحية المالك، وتدقيق بلا قيمة',
        () async {
      await putSetting('themeMode', 'dark', revision: 1);
      await putSetting('ftthPartnerId', '42', revision: 1);
      final owner = await login();
      final manager = await pairRole(owner, 'manager');
      final viewer = await pairViewer(owner);

      final write = await client.put('/api/v1/settings/themeMode',
          token: manager,
          idempotencyKey: 'set-1',
          body: {'value': 'light', 'expectedRevision': 1});
      expect(write.status, 200, reason: write.text);
      expect(write.data!['revision'], 2);

      final replay = await client.put('/api/v1/settings/themeMode',
          token: manager,
          idempotencyKey: 'set-1',
          body: {'value': 'light', 'expectedRevision': 1});
      expect(replay.status, 200);
      expect(replay.data!['revision'], 2);
      final stored = await env.db.rawQuery(
          "SELECT value_json, revision FROM settings WHERE key = 'themeMode'");
      expect(stored.first['value_json'], '"light"');
      expect(stored.first['revision'], 2);

      final stale = await client.put('/api/v1/settings/themeMode',
          token: manager,
          idempotencyKey: 'set-2',
          body: {'value': 'blue', 'expectedRevision': 1});
      expect(stale.status, 409, reason: stale.text);

      final sensitiveDenied = await client.put('/api/v1/settings/ftthPartnerId',
          token: manager,
          idempotencyKey: 'set-3',
          body: {'value': '99', 'expectedRevision': 1});
      expect(sensitiveDenied.status, 403);

      final sensitiveOwner = await client.put('/api/v1/settings/ftthPartnerId',
          token: owner,
          idempotencyKey: 'set-4',
          body: {'value': '99', 'expectedRevision': 1});
      expect(sensitiveOwner.status, 200, reason: sensitiveOwner.text);

      final secret = await client.put('/api/v1/settings/portalPassword',
          token: owner,
          idempotencyKey: 'set-5',
          body: {'value': 'x', 'expectedRevision': 0});
      expect(secret.status, 404);
      final unknown = await client.put('/api/v1/settings/brandNewSetting',
          token: owner,
          idempotencyKey: 'set-6',
          body: {'value': 'x', 'expectedRevision': 0});
      expect(unknown.status, 404);

      final viewerDenied = await client.put('/api/v1/settings/themeMode',
          token: viewer,
          idempotencyKey: 'set-7',
          body: {'value': 'dark', 'expectedRevision': 2});
      expect(viewerDenied.status, 403);

      final secretValue = await client.put('/api/v1/settings/themeMode',
          token: owner,
          idempotencyKey: 'set-8',
          body: {
            'value': {
              'nested': {'password': 'x'}
            },
            'expectedRevision': 2,
          });
      expect(secretValue.status, 400);
      final unchanged = await env.db
          .rawQuery("SELECT value_json FROM settings WHERE key = 'themeMode'");
      expect(unchanged.first['value_json'], '"light"');

      final audits = await env.db.rawQuery(
          "SELECT resource, detail_json FROM api_audit_log WHERE action = 'settings.put' ORDER BY seq ASC");
      expect(audits.length, 2);
      for (final row in audits) {
        expect('${row['detail_json']}', isNot(contains('light')));
        expect('${row['detail_json']}', isNot(contains('99')));
      }
      expect('${audits.first['detail_json']}', contains('themeMode'));
    });
  });

  group('تصحيح التدقيق عبر الـAPI', () {
    Future<void> subscriber(
            String id, String portal, int seq, double opening) =>
        env.db.insert('subscribers', {
          'id': id,
          'portal_subscription_id': portal,
          'username': 'u$portal',
          'name': 'مشترك $portal',
          'phone': '0770000$seq',
          'opening_debt': opening,
          'ledger_adjust': 0,
          'ledger_version': 1,
          'legacy_debt': 0,
          'suspended': 0,
          'legacy_seq': seq,
          'raw_json': '{}',
          'created_at': '',
          'updated_at': '',
        });

    Future<void> tx(String rowUid, int seq, String id, String opId, String type,
            double amount, String customerId) =>
        env.db.insert('transactions', {
          'row_uid': rowUid,
          'legacy_seq': seq,
          'origin': 'legacy',
          'id': id,
          'op_id': opId,
          'kind': type == 'income' ? 'payment' : type,
          'raw_type': type,
          'amount': amount,
          'subscriber_id': customerId,
          'source': 'local',
          'removed': 0,
          'raw_json': '{}',
        });

    Future<void> seedCorrectionTargets() async {
      await subscriber('C-1', '11516856', 1, 0);
      await subscriber('C-2', '11517000', 2, 0);
      await subscriber('C-3', '11865738', 3, 45000);
      await tx('R-1', 1, 'TX-1', 'OP-1', 'income', 35000, 'C-1');
      await tx('R-2', 2, 'TX-2', 'OP-2', 'income', 35000, 'C-2');
      await tx('R-3', 3, 'TX-3', 'OP-3', 'waiver', 10000, 'C-3');
    }

    test('الخطة من القاعدة، التطبيق مرة واحدة، والصلاحية للمالك فقط', () async {
      await seedCorrectionTargets();
      final owner = await login();
      final managerCode = await client.post('/api/v1/devices/pairing-code',
          token: owner, body: {'role': 'manager'});
      final managerPair = await client.post('/api/v1/auth/pair', body: {
        'code': managerCode.data!['code'],
        'deviceName': 'مدير',
        'platform': 'test',
      });
      final manager = managerPair.data!['token'] as String;

      final plan =
          await client.get('/api/v1/finance/audit-corrections', token: owner);
      expect(plan.status, 200, reason: plan.text);
      expect(plan.data!['ok'], true);
      expect(plan.data!['applied'], false);
      expect((plan.data!['addCharges'] as List).length, 2);
      expect((plan.data!['reclassify'] as List).length, 1);
      expect((plan.data!['before'] as Map).length, 3);

      final denied =
          await client.get('/api/v1/finance/audit-corrections', token: manager);
      expect(denied.status, 403);

      final noKey = await client
          .post('/api/v1/finance/audit-corrections', token: owner, body: {});
      expect(noKey.status, 400);

      final applied = await client.post('/api/v1/finance/audit-corrections',
          token: owner, idempotencyKey: 'ac-1', body: {});
      expect(applied.status, 200, reason: applied.text);
      expect(applied.data!['operationId'], 'audit-2026-12-03-v1');

      expect(await countRows('SELECT COUNT(*) AS n FROM audit_corrections'), 1);
      expect(
          await countRows(
              "SELECT COUNT(*) AS n FROM transactions WHERE op_id LIKE 'audit-2026-12-03-v1:%'"),
          2);
      final reclassified = await env.db
          .rawQuery("SELECT raw_type FROM transactions WHERE row_uid = 'R-3'");
      expect(reclassified.first['raw_type'], 'income');

      final replay = await client.post('/api/v1/finance/audit-corrections',
          token: owner, idempotencyKey: 'ac-1', body: {});
      expect(replay.status, 200);
      expect(await countRows('SELECT COUNT(*) AS n FROM audit_corrections'), 1);

      final afterPlan =
          await client.get('/api/v1/finance/audit-corrections', token: owner);
      expect(afterPlan.data!['applied'], true);

      final second = await client.post('/api/v1/finance/audit-corrections',
          token: owner, idempotencyKey: 'ac-2', body: {});
      expect(second.status, 409, reason: second.text);
    });
  });

  group('النسخ الاحتياطي عبر الـAPI', () {
    test('الاحتفاظ: معاينة بلا حذف، والمحمية تبقى، والحذف مدقق', () async {
      await seed('local_ledger');
      final owner = await login();
      Future<String> create(String key) async {
        final created = await client.post('/api/v1/backups',
            token: owner,
            idempotencyKey: key,
            body: {'passphrase': 'correct horse battery staple'});
        expect(created.status, 201, reason: created.text);
        return created.data!['backupId'] as String;
      }

      final first = await create('ret-1');
      final second = await create('ret-2');
      final third = await create('ret-3');
      final protect = await client.put('/api/v1/backups/$first/protect',
          token: owner, idempotencyKey: 'ret-p', body: {'protected': true});
      expect(protect.status, 200, reason: protect.text);

      File artifact(String id) => File(
          '${env.dbPath}.backups${Platform.pathSeparator}$id.milano-backup.json');
      const policy = {'daily': 1, 'weekly': 1, 'monthly': 1};
      final preview = await client.post('/api/v1/backups/retention',
          token: owner, idempotencyKey: 'ret-dry', body: policy);
      expect(preview.status, 200, reason: preview.text);
      expect(preview.data!['dryRun'], true);
      expect(preview.data!['toDelete'], [second]);
      expect(await artifact(second).exists(), true);

      final applied = await client.post('/api/v1/backups/retention',
          token: owner,
          idempotencyKey: 'ret-apply',
          body: {...policy, 'apply': true, 'warnBytes': 1});
      expect(applied.data!['deleted'], [second], reason: applied.text);
      expect(applied.data!['overLimit'], true);
      expect(await artifact(second).exists(), false);
      expect(await artifact(first).exists(), true);
      expect(await artifact(third).exists(), true);
      expect(
          await countRows(
              "SELECT COUNT(*) AS n FROM api_audit_log WHERE action = 'backup.retention_delete'"),
          1);
    });

    test('إنشاء نسخة مشفرة موثقة، قائمة، تفاصيل، تنزيل محروس، وتحقق', () async {
      await seed('local_ledger');
      final owner = await login();
      final viewer = await pairViewer(owner);

      final denied = await client.post('/api/v1/backups',
          token: viewer,
          idempotencyKey: 'bk-denied',
          body: {'passphrase': 'viewer cannot backup'});
      expect(denied.status, 403);

      final short = await client.post('/api/v1/backups',
          token: owner,
          idempotencyKey: 'bk-short',
          body: {'passphrase': 'short'});
      expect(short.status, 400);

      const passphrase = 'correct horse battery staple';
      final created = await client.post('/api/v1/backups',
          token: owner,
          idempotencyKey: 'bk-1',
          body: {'passphrase': passphrase});
      expect(created.status, 201, reason: created.text);
      final id = created.data!['backupId'] as String;
      final sha = created.data!['sha256'] as String;
      expect((created.data!['manifest'] as Map)['backupId'], id);

      final file = File(
          '${env.dbPath}.backups${Platform.pathSeparator}$id.milano-backup.json');
      expect(await file.exists(), true);
      final envelope = await file.readAsString();
      expect(envelope.contains('مشترك تجريبي 1'), false);
      expect(envelope.contains(passphrase), false);

      final replay = await client.post('/api/v1/backups',
          token: owner,
          idempotencyKey: 'bk-1',
          body: {'passphrase': passphrase});
      expect(replay.status, 201);
      expect(replay.data!['backupId'], id);

      final list = await client.get('/api/v1/backups', token: owner);
      expect(list.status, 200, reason: list.text);
      expect(list.data!['total'], 1);
      expect(((list.data!['items'] as List).first as Map)['backupId'], id);
      final point = list.data!['lastRestorePoint'] as Map;
      expect(point['backupId'], id);
      expect(point['ageSeconds'], greaterThanOrEqualTo(0));

      final detail = await client.get('/api/v1/backups/$id', token: owner);
      expect(detail.status, 200, reason: detail.text);
      expect(detail.data!['status'], 'queued');
      expect((detail.data!['manifest'] as Map)['backupId'], id);

      final download =
          await client.get('/api/v1/backups/$id/envelope', token: owner);
      expect(download.status, 200, reason: download.text);
      expect(download.data!['sha256'], sha);
      expect((download.data!['envelope'] as String).length, envelope.length);

      final verify =
          await client.get('/api/v1/backups/$id/verify', token: owner);
      expect(verify.data!['valid'], true);

      await file.writeAsString('$envelope ');
      final tampered =
          await client.get('/api/v1/backups/$id/envelope', token: owner);
      expect(tampered.status, 409);
      final verifyBad =
          await client.get('/api/v1/backups/$id/verify', token: owner);
      expect(verifyBad.data!['valid'], false);
      // نسخة تالفة لا تُعرض كنقطة استعادة.
      final stale = await client.get('/api/v1/backups', token: owner);
      expect(stale.data!['lastRestorePoint'], isNull);

      final audits = await env.db.rawQuery(
          "SELECT detail_json FROM api_audit_log WHERE action = 'backup.create'");
      expect(audits.length, 1);
      expect('${audits.first['detail_json']}', isNot(contains(passphrase)));
      expect('${audits.first['detail_json']}', contains(id));
    });
  });

  group('الواتساب المركزي عبر البوابة', () {
    Future<void> seedSubscriber() async {
      await env.db.insert('subscribers', {
        'id': 'C-WA',
        'portal_subscription_id': 'S-WA',
        'username': 'wa-sub',
        'name': 'مشترك واتساب',
        'phone': '9647700000001',
        'opening_debt': 0,
        'ledger_adjust': 0,
        'ledger_version': 1,
        'legacy_debt': 0,
        'suspended': 0,
        'legacy_seq': 1,
        'raw_json': '{}',
        'created_at': '',
        'updated_at': '',
      });
      await env.db.insert('wa_revisions', {
        'subscriber_id': 'S-WA',
        'rev': 7,
        'at': now.subtract(const Duration(minutes: 1)).toIso8601String(),
      });
    }

    Future<void> setConsent(String token, String status) async {
      final res = await client.put('/api/v1/messaging/consent/S-WA',
          token: token,
          idempotencyKey: 'consent-$status',
          body: {'status': status});
      expect(res.status, 200, reason: res.text);
    }

    Future<_Res> enqueue(String token,
            {String key = 'wa-1', Map<String, Object?> extra = const {}}) =>
        client.post('/api/v1/messaging/messages',
            token: token,
            idempotencyKey: key,
            body: {
              'subscriberId': 'S-WA',
              'eventType': 'debtReminder',
              'text': 'تذكير ودّي بمبلغ مستحق',
              'kind': 'reminder',
              'expiresAt': now.add(const Duration(hours: 1)).toIso8601String(),
              ...extra,
            });

    test('التجهيز: الموافقة شرط، الهاتف من المشترك، والتكرار آمن', () async {
      await seedSubscriber();
      final token = await login();

      final noConsent = await enqueue(token);
      expect(noConsent.status, 409, reason: noConsent.text);
      expect((noConsent.error!)['code'], 'consent_required');
      expect(await countRows('SELECT COUNT(*) AS n FROM wa_outbox'), 0);

      await setConsent(token, 'optedIn');

      final withPhone = await enqueue(token,
          key: 'wa-phone', extra: {'phone': '9647000000000'});
      expect(withPhone.status, 400);

      final created = await enqueue(token);
      expect(created.status, 200, reason: created.text);
      final opId = created.data!['opId'] as String;
      final rows = await env.db.rawQuery(
          'SELECT payload_json, subscriber_id FROM wa_outbox WHERE op_id = ?',
          [opId]);
      expect(rows.length, 1);
      final payload =
          jsonDecode('${rows.first['payload_json']}') as Map<String, dynamic>;
      expect(payload['phone'], '9647700000001');
      expect(payload['validationRequired'], true);
      expect(payload['subscriberRevision'], 7);

      final replay = await enqueue(token);
      expect(replay.status, 200);
      expect(replay.data!['opId'], opId);
      expect(await countRows('SELECT COUNT(*) AS n FROM wa_outbox'), 1);

      final dry = await enqueue(token, key: 'wa-dry', extra: {'dryRun': true});
      expect(dry.status, 200, reason: dry.text);
      expect('${dry.data!['idempotencyKey']}'.startsWith('dry:'), true);

      final badExpiry = await enqueue(token, key: 'wa-bad', extra: {
        'expiresAt': now.subtract(const Duration(hours: 1)).toIso8601String()
      });
      expect(badExpiry.status, 400);
    });

    test('الدفعة: تحقق كامل قبل الكتابة، تكرار آمن، وحد 200', () async {
      await seedSubscriber();
      final token = await login();
      await setConsent(token, 'optedIn');

      Map<String, Object?> item(String key) => {
            'idempotencyKey': key,
            'subscriberId': 'S-WA',
            'eventType': 'debtReminder',
            'text': 'رسالة $key',
            'kind': 'reminder',
            'expiresAt': now.add(const Duration(hours: 1)).toIso8601String(),
          };

      Future<_Res> batch(String header,
              {List<Map<String, Object?>>? messages}) =>
          client.post('/api/v1/messaging/messages/batch',
              token: token,
              idempotencyKey: header,
              body: {
                'messages': messages ?? [item('b-1'), item('b-2')],
              });

      final first = await batch('batch-1');
      expect(first.status, 200, reason: first.text);
      expect(first.data!['created'], 2);
      final results = (first.data!['results'] as List).cast<Map>();
      expect(results.length, 2);

      final sameHeader = await batch('batch-1');
      expect(sameHeader.data!['created'], 2,
          reason: 'نفس مفتاح الطلب يعيد الرد المحفوظ');
      expect((sameHeader.data!['results'] as List)[0]['opId'],
          results[0]['opId']);

      final replay = await batch('batch-1b');
      expect(replay.data!['created'], 0);
      expect(replay.data!['duplicates'], 2);
      expect((replay.data!['results'] as List)[0]['opId'], results[0]['opId']);
      expect(await countRows('SELECT COUNT(*) AS n FROM wa_outbox'), 2);

      final bad = await batch('batch-2', messages: [
        item('b-3'),
        {'subscriberId': 'S-WA'},
      ]);
      expect(bad.status, 400, reason: bad.text);
      expect(await countRows('SELECT COUNT(*) AS n FROM wa_outbox'), 2,
          reason: 'الدفعة الخاطئة لا تنشئ شيئاً');

      final empty = await batch('batch-3', messages: []);
      expect(empty.status, 400);

      final tooMany = await batch('batch-4', messages: [
        for (var i = 0; i < 201; i++) item('m-$i'),
      ]);
      expect(tooMany.status, 400);
    });

    test('الإرسال: يمر عبر البوابة مرة واحدة، والاستلام ليس تسليماً', () async {
      await seedSubscriber();
      final token = await login();
      await setConsent(token, 'optedIn');
      final created = await enqueue(token, key: 'wa-send');
      expect(created.status, 200, reason: created.text);
      final opId = created.data!['opId'] as String;

      final sent = await client.post('/api/v1/messaging/outbox/$opId/send',
          token: token, idempotencyKey: 'send-1');
      expect(sent.status, 200, reason: sent.text);
      expect(sent.data!['accepted'], true);
      expect(sent.data!['delivered'], false);
      expect(gateway.sent.length, 1);
      expect(gateway.sent.first.validationRequired, true);
      expect(gateway.sent.first.subscriberId, 'S-WA');
      expect(gateway.sent.first.phone, '9647700000001');
      final row = await env.db
          .rawQuery('SELECT status FROM wa_outbox WHERE op_id = ?', [opId]);
      expect(row.first['status'], 'accepted');

      final replay = await client.post('/api/v1/messaging/outbox/$opId/send',
          token: token, idempotencyKey: 'send-1');
      expect(replay.status, 200);
      expect(gateway.sent.length, 1);

      final again = await client.post('/api/v1/messaging/outbox/$opId/send',
          token: token, idempotencyKey: 'send-2');
      expect(again.status, 409, reason: again.text);
    });

    test('فشل البوابة يعيد الرسالة للطابور ولا يعلن نجاحاً', () async {
      await seedSubscriber();
      final token = await login();
      await setConsent(token, 'optedIn');
      final created = await enqueue(token, key: 'wa-fail');
      final opId = created.data!['opId'] as String;

      gateway.error = const GatewayOffline('انقطاع تجريبي');
      final failed = await client.post('/api/v1/messaging/outbox/$opId/send',
          token: token, idempotencyKey: 'send-fail-1');
      expect(failed.status, 503, reason: failed.text);
      expect(gateway.sent, isEmpty);
      final row = await env.db
          .rawQuery('SELECT status FROM wa_outbox WHERE op_id = ?', [opId]);
      expect(row.first['status'], 'queued');

      gateway.error = null;
      final retried = await client.post('/api/v1/messaging/outbox/$opId/send',
          token: token, idempotencyKey: 'send-fail-2');
      expect(retried.status, 200, reason: retried.text);
      expect(gateway.sent.length, 1);
    });

    test('الإيقاف الطارئ والموافقة الملغاة يمنعان الإرسال', () async {
      await seedSubscriber();
      final token = await login();
      await setConsent(token, 'optedIn');
      final created = await enqueue(token, key: 'wa-block');
      final opId = created.data!['opId'] as String;

      final stop = await client.post('/api/v1/messaging/emergency-stop',
          token: token, idempotencyKey: 'stop-wa', body: {'active': true});
      expect(stop.status, 200);
      final blocked = await client.post('/api/v1/messaging/outbox/$opId/send',
          token: token, idempotencyKey: 'send-block-1');
      expect(blocked.status, 409, reason: blocked.text);
      expect(gateway.sent, isEmpty);

      await client.post('/api/v1/messaging/emergency-stop',
          token: token,
          idempotencyKey: 'stop-wa-clear',
          body: {'active': false});
      await setConsent(token, 'optedOut');
      final denied = await client.post('/api/v1/messaging/outbox/$opId/send',
          token: token, idempotencyKey: 'send-block-2');
      expect(denied.status, 409, reason: denied.text);
      expect((denied.error!)['code'], 'consent_required');
      expect(gateway.sent, isEmpty);
      final row = await env.db
          .rawQuery('SELECT status FROM wa_outbox WHERE op_id = ?', [opId]);
      expect(row.first['status'], 'queued');
    });

    test('إلغاء التذكيرات القديمة لا يمس رسائل العمليات المرسلة', () async {
      await seedSubscriber();
      final token = await login();
      await setConsent(token, 'optedIn');
      Future<void> row(String op, String kind, String type, String status) =>
          env.db.insert('wa_outbox', {
            'op_id': op,
            'kind': kind,
            'payload_json': '{}',
            'status': status,
            'rejected': 0,
            'subscriber_id': 'S-WA',
            'event_type': type,
            'created_at': now.toIso8601String(),
          });
      await row('r1', 'reminder', 'debtReminder', 'queued');
      await row('r2', 'reminder', 'expiry3d', 'held');
      await row('o1', 'operation', 'debtPaid', 'queued');
      await row('r3', 'reminder', 'debtReminder', 'sent');

      final res = await client.post('/api/v1/messaging/cancel-stale',
          token: token,
          idempotencyKey: 'cancel-stale-1',
          body: {
            'subscriberId': 'S-WA',
            'eventTypes': ['debtReminder', 'expiry3d'],
            'reason': 'paid',
          });
      expect(res.status, 200, reason: res.text);
      expect(res.data!['cancelled'], 2);
      final statuses = {
        for (final r in await env.db
            .rawQuery('SELECT op_id, status FROM wa_outbox ORDER BY op_id'))
          '${r['op_id']}': '${r['status']}'
      };
      expect(statuses['r1'], 'cancelled');
      expect(statuses['r2'], 'cancelled');
      expect(statuses['o1'], 'queued');
      expect(statuses['r3'], 'sent');
    });

    test('التحكم بالجدولة الخلفية: معطّلة افتراضياً ثم تفعيل وإيقاف', () async {
      final token = await login();

      final initial =
          await client.get('/api/v1/messaging/dispatcher', token: token);
      expect(initial.status, 200, reason: initial.text);
      expect(initial.data!['enabled'], false);
      expect(initial.data!['running'], false);
      expect(initial.data!['primary'], true);

      final enabled = await client.put('/api/v1/messaging/dispatcher',
          token: token, idempotencyKey: 'disp-1', body: {'enabled': true});
      expect(enabled.status, 200, reason: enabled.text);
      expect(enabled.data!['enabled'], true);
      expect(enabled.data!['running'], true);

      final tick = await client.post('/api/v1/messaging/dispatcher/tick',
          token: token, idempotencyKey: 'disp-tick');
      expect(tick.status, 200, reason: tick.text);
      expect(tick.data!['skipped'], false);

      final disabled = await client.put('/api/v1/messaging/dispatcher',
          token: token, idempotencyKey: 'disp-2', body: {'enabled': false});
      expect(disabled.data!['enabled'], false);
      expect(disabled.data!['running'], false);

      final viewerDenied = await client.put('/api/v1/messaging/dispatcher',
          token: await pairViewer(token),
          idempotencyKey: 'disp-3',
          body: {'enabled': true});
      expect(viewerDenied.status, 403);
    });

    test('القوالب وإدارة المواعيد: حفظ وتفعيل وإعادة جدولة آمنة', () async {
      final token = await login();

      final empty =
          await client.get('/api/v1/messaging/templates', token: token);
      expect(empty.status, 200, reason: empty.text);
      expect(empty.data!['items'], isEmpty);

      final saved = await client.put(
          '/api/v1/messaging/templates/debtReminder/soft',
          token: token,
          idempotencyKey: 'tpl-1',
          body: {'text': 'تذكير لطيف', 'name': 'لطيف'});
      expect(saved.status, 200, reason: saved.text);
      await client.put('/api/v1/messaging/templates/debtReminder/firm',
          token: token,
          idempotencyKey: 'tpl-2',
          body: {'text': 'تذكير حازم'});

      final activated = await client.post(
          '/api/v1/messaging/templates/debtReminder/active',
          token: token,
          idempotencyKey: 'tpl-act',
          body: {'variantId': 'soft'});
      expect(activated.status, 200, reason: activated.text);
      final missing = await client.post(
          '/api/v1/messaging/templates/debtReminder/active',
          token: token,
          idempotencyKey: 'tpl-act-2',
          body: {'variantId': 'nope'});
      expect(missing.status, 404);

      final list =
          await client.get('/api/v1/messaging/templates', token: token);
      final items = (list.data!['items'] as List).cast<Map>();
      expect(items.length, 2);
      expect(
          items.firstWhere((e) => e['variantId'] == 'soft')['active'], true);
      expect(
          items.firstWhere((e) => e['variantId'] == 'firm')['active'], false);

      Future<void> outboxRow(String op, String status) => env.db.insert(
            'wa_outbox',
            {
              'op_id': op,
              'kind': 'reminder',
              'payload_json': jsonEncode({
                'scheduledAt': now.toIso8601String(),
                'expiresAt':
                    now.add(const Duration(hours: 1)).toIso8601String(),
              }),
              'status': status,
              'rejected': 0,
              'created_at': now.toIso8601String(),
              'expires_at': now.add(const Duration(hours: 1)).toIso8601String(),
            },
          );
      await outboxRow('op-sched', 'queued');
      await outboxRow('op-sent', 'sent');

      final newTime = now.add(const Duration(minutes: 30));
      final moved = await client.patch(
          '/api/v1/messaging/outbox/op-sched/schedule',
          token: token,
          idempotencyKey: 'sched-1',
          body: {'scheduledAt': newTime.toIso8601String()});
      expect(moved.status, 200, reason: moved.text);
      final row = await env.db.rawQuery(
          'SELECT scheduled_at, payload_json FROM wa_outbox WHERE op_id = ?',
          ['op-sched']);
      expect(row.first['scheduled_at'], newTime.toUtc().toIso8601String());
      expect(jsonDecode('${row.first['payload_json']}')['scheduledAt'],
          newTime.toUtc().toIso8601String(),
          reason: 'الحمولة تُحدّث مع الصف في نفس المعاملة');

      final afterExpiry = await client.patch(
          '/api/v1/messaging/outbox/op-sched/schedule',
          token: token,
          idempotencyKey: 'sched-2',
          body: {
            'scheduledAt': now.add(const Duration(hours: 2)).toIso8601String()
          });
      expect(afterExpiry.status, 400, reason: afterExpiry.text);

      final sent = await client.patch(
          '/api/v1/messaging/outbox/op-sent/schedule',
          token: token,
          idempotencyKey: 'sched-3',
          body: {'scheduledAt': newTime.toIso8601String()});
      expect(sent.status, 409, reason: sent.text);
    });

    test('السيرفر الاحتياطي يرفض إرسال الواتساب', () async {
      await seedSubscriber();
      final token = await login();
      await setConsent(token, 'optedIn');
      final created = await enqueue(token, key: 'wa-backup');
      final opId = created.data!['opId'] as String;

      final backup = MilanoApiServer(
        db: env.db,
        portalAuthenticator: _FakePortal(),
        clock: () => now,
        random: Random(8),
        extraRoutes: centralDomainRoutes(env.db,
            clock: () => now, gateway: gateway, primary: false),
      );
      await backup.start();
      final backupClient = _Client(backup.baseUri);
      try {
        final res = await backupClient.post(
            '/api/v1/messaging/outbox/$opId/send',
            token: token,
            idempotencyKey: 'send-backup');
        expect(res.status, 409, reason: res.text);
        expect((res.error!)['code'], 'backup_role');
        expect(gateway.sent, isEmpty);
      } finally {
        backupClient.close();
        await backup.close();
      }
    });
  });

  group('المخزون عبر الـAPI', () {
    test('منتج ثم استلام وإخراج ومرتجع وجرد وسجل حركات', () async {
      final token = await login();

      final created = await client.post('/api/v1/inventory/products',
          token: token,
          idempotencyKey: 'prd-1',
          body: {'name': 'راوتر', 'barcode': 'BC-100', 'salePrice': 25000});
      expect(created.status, 201, reason: created.text);
      final productId = created.data!['id'] as String;
      final replay = await client.post('/api/v1/inventory/products',
          token: token,
          idempotencyKey: 'prd-1',
          body: {'name': 'راوتر', 'barcode': 'BC-100', 'salePrice': 25000});
      expect(replay.data!['id'], productId);

      final product = await client
          .get('/api/v1/inventory/products/$productId', token: token);
      expect(product.data!['product']['barcode'], 'BC-100');
      expect((product.data!['stock'] as Map)['quantity'], 0);

      final received = await client.post('/api/v1/inventory/receipts',
          token: token,
          idempotencyKey: 'rcv-1',
          body: {
            'productId': productId,
            'quantity': 10,
            'unitCost': 1000,
            'extraCost': 500,
            'source': 'purchase',
            'sourceId': 'INV-1',
          });
      expect(received.status, 200, reason: received.text);
      expect(received.data!['avgCost'], 1050);

      final stock = await client.get('/api/v1/inventory/stock', token: token);
      final stockItem = ((stock.data!['items'] as List).first as Map);
      expect(stockItem['quantity'], 10);
      expect(stockItem['avgCost'], 1050);

      final issued = await client.post('/api/v1/inventory/issues',
          token: token,
          idempotencyKey: 'iss-1',
          body: {'productId': productId, 'quantity': 4, 'source': 'sale'});
      expect(issued.status, 200, reason: issued.text);
      expect(issued.data!['totalCost'], 4200);

      final returned = await client.post('/api/v1/inventory/returns',
          token: token,
          idempotencyKey: 'ret-1',
          body: {
            'productId': productId,
            'quantity': 4,
            'originalUnitCost': 1050,
          });
      expect(returned.status, 200, reason: returned.text);
      expect(returned.data!['quantityAfter'], 10);

      final count = await client.post('/api/v1/inventory/counts',
          token: token,
          idempotencyKey: 'cnt-1',
          body: {
            'productId': productId,
            'countedQuantity': 9,
            'note': 'جرد دوري'
          });
      expect(count.status, 200, reason: count.text);
      expect(count.data!['difference'], -1);

      final movements = await client.get(
          '/api/v1/inventory/movements?productId=$productId',
          token: token);
      expect((movements.data!['items'] as List).length, 4);
      final history = await client.get(
          '/api/v1/inventory/cost-history?productId=$productId',
          token: token);
      expect((history.data!['items'] as List).length, 3);

      final viewer = await pairViewer(token);
      final viewerRead =
          await client.get('/api/v1/inventory/products', token: viewer);
      expect(viewerRead.status, 200);
      final viewerWrite = await client.post('/api/v1/inventory/products',
          token: viewer, idempotencyKey: 'prd-v', body: {'name': 'ممنوع'});
      expect(viewerWrite.status, 403);
    });

    test('الجرد: التسجيل منفصل عن اعتماد التسوية ويُفرض على السيرفر', () async {
      final owner = await login();
      Future<String> pair(String role) async {
        final code = await client.post('/api/v1/devices/pairing-code',
            token: owner, body: {'role': role});
        final paired = await client.post('/api/v1/auth/pair', body: {
          'code': code.data!['code'],
          'deviceName': 'جهاز $role',
          'platform': 'test',
        });
        expect(paired.status, 200, reason: paired.text);
        return paired.data!['token'] as String;
      }

      final manager = await pair('manager');
      final employee = await pair('employee');
      final created = await client.post('/api/v1/inventory/products',
          token: owner,
          idempotencyKey: 'cp-prd',
          body: {'name': 'كيبل', 'unit': 'متر'});
      expect(created.status, 201, reason: created.text);
      final pid = created.data!['id'] as String;
      final rec = await client.post('/api/v1/inventory/receipts',
          token: owner,
          idempotencyKey: 'cp-rec',
          body: {'productId': pid, 'quantity': 10, 'unitCost': 100});
      expect(rec.status, 200, reason: rec.text);

      Map<String, Object> body(num q) =>
          {'productId': pid, 'countedQuantity': q, 'note': 'جرد'};

      // موظف بلا inventory.count: مرفوض.
      final denied = await client.post('/api/v1/inventory/counts',
          token: employee, idempotencyKey: 'cp-1', body: body(7));
      expect(denied.status, 403, reason: denied.text);

      // مدير: يُسجَّل مقترح فقط والرصيد لا يتغير.
      final proposed = await client.post('/api/v1/inventory/counts',
          token: manager, idempotencyKey: 'cp-2', body: body(7));
      expect(proposed.status, 202, reason: proposed.text);
      final proposal = proposed.data!['proposal'] as Map;
      expect(proposal['status'], 'pending');
      expect(proposal['recordedQuantity'], 10);
      expect(await countRows('SELECT quantity FROM inv_stock WHERE product_id = ?', [pid]), 10);

      // إعادة الإرسال بنفس المفتاح: لا مقترح ثانٍ.
      final replay = await client.post('/api/v1/inventory/counts',
          token: manager, idempotencyKey: 'cp-2', body: body(7));
      expect(replay.status, 202);
      expect(await countRows('SELECT COUNT(*) FROM inv_count_proposals'), 1);

      final id = proposal['id'] as String;
      // المدير لا يملك inventory.adjust: لا يعتمد.
      final selfApprove = await client.post(
          '/api/v1/inventory/counts/proposals/$id/decision',
          token: manager, idempotencyKey: 'cp-3', body: {'approve': true});
      expect(selfApprove.status, 403, reason: selfApprove.text);
      expect(await countRows('SELECT quantity FROM inv_stock WHERE product_id = ?', [pid]), 10);

      // المالك يعتمد فتُطبَّق التسوية مرة واحدة.
      final ok = await client.post(
          '/api/v1/inventory/counts/proposals/$id/decision',
          token: owner, idempotencyKey: 'cp-4', body: {'approve': true});
      expect(ok.status, 200, reason: ok.text);
      expect((ok.data!['proposal'] as Map)['status'], 'approved');
      expect(await countRows('SELECT quantity FROM inv_stock WHERE product_id = ?', [pid]), 7);

      // قرار ثانٍ على نفس المقترح مرفوض (لا تسوية مزدوجة).
      final again = await client.post(
          '/api/v1/inventory/counts/proposals/$id/decision',
          token: owner, idempotencyKey: 'cp-5', body: {'approve': true});
      expect(again.status, 409, reason: again.text);
      expect(await countRows('SELECT quantity FROM inv_stock WHERE product_id = ?', [pid]), 7);

      // مقترح قديم الرصيد: يُمنع اعتماده بعد تغيّر الرصيد.
      final p2 = await client.post('/api/v1/inventory/counts',
          token: manager, idempotencyKey: 'cp-6', body: body(5));
      final id2 = (p2.data!['proposal'] as Map)['id'] as String;
      await client.post('/api/v1/inventory/receipts',
          token: owner, idempotencyKey: 'cp-7',
          body: {'productId': pid, 'quantity': 3, 'unitCost': 100});
      final stale = await client.post(
          '/api/v1/inventory/counts/proposals/$id2/decision',
          token: owner, idempotencyKey: 'cp-8', body: {'approve': true});
      expect(stale.status, 409, reason: stale.text);
      final rej = await client.post(
          '/api/v1/inventory/counts/proposals/$id2/decision',
          token: owner, idempotencyKey: 'cp-9', body: {'approve': false});
      expect((rej.data!['proposal'] as Map)['status'], 'rejected');

      // المالك مباشرة: تسوية فورية كما كان.
      final direct = await client.post('/api/v1/inventory/counts',
          token: owner, idempotencyKey: 'cp-10', body: body(9));
      expect(direct.status, 200, reason: direct.text);
    });

    test('الواتساب: المراقبة والتحكم بصلاحيات منفصلة تُفرض على السيرفر', () async {
      final owner = await login();
      Future<String> pair(String role) async {
        final code = await client.post('/api/v1/devices/pairing-code',
            token: owner, body: {'role': role});
        final paired = await client.post('/api/v1/auth/pair', body: {
          'code': code.data!['code'],
          'deviceName': 'جهاز $role',
          'platform': 'test',
        });
        return paired.data!['token'] as String;
      }

      final employee = await pair('employee');
      final viewer = await pair('viewer');
      final manager = await pair('manager');
      for (final t in [employee, viewer]) {
        for (final path in [
          '/api/v1/messaging/state',
          '/api/v1/messaging/outbox',
          '/api/v1/messaging/dispatcher'
        ]) {
          expect((await client.get(path, token: t)).status, 403, reason: path);
        }
        for (final path in [
          '/api/v1/messaging/emergency-stop',
          '/api/v1/messaging/outbox/x/send',
          '/api/v1/messaging/outbox/x/retry',
          '/api/v1/messaging/outbox/x/cancel',
          '/api/v1/messaging/cancel-stale',
        ]) {
          final r = await client.post(path,
              token: t, idempotencyKey: 'wa-$path', body: {'enabled': true});
          expect(r.status, 403, reason: path);
        }
      }
      // الإيقاف الطارئ يبقى متاحاً لمن يملك messaging.write (أمان)، ورفعه يتطلب settings.write.
      final viewerStop = await client.post('/api/v1/messaging/emergency-stop',
          token: viewer, idempotencyKey: 'wa-stop-v', body: {'enabled': true});
      expect(viewerStop.status, 403);
      expect((await client.get('/api/v1/messaging/state', token: manager)).status, 200);
      expect((await client.get('/api/v1/messaging/state', token: owner)).status, 200);
    });

    test('الترقيم: 3100 صنف بأسماء مكررة تُجلب كاملة بلا تكرار ولا اقتطاع (أصناف وأرصدة)', () async {
      final token = await login();
      final inv = InventoryService(db: env.db, now: () => now);
      const n = 3100;
      for (var i = 0; i < n; i++) {
        await inv.createProduct(id: 'P$i', name: 'صنف ${i % 40}'); // أسماء مكررة عمداً
        await inv.receiveStock(
            productId: 'P$i', quantity: 1 + i % 7, unitCost: 10, source: 'test');
      }
      final ids = <String>[];
      var total = -1;
      for (var offset = 0;; offset += 200) {
        final res = await client.get(
            '/api/v1/inventory/products?limit=200&offset=$offset',
            token: token);
        expect(res.status, 200, reason: res.text);
        total = res.data!['total'] as int;
        final items = (res.data!['items'] as List).cast<Map>();
        if (items.isEmpty) break;
        ids.addAll([for (final i in items) i['id'] as String]);
        if (ids.length >= total) break;
      }
      expect(total, n);
      expect(ids.length, n);
      expect(ids.toSet().length, n, reason: 'تكرار بين الصفحات');
      final stockIds = <String>{};
      var stockRows = 0;
      for (var offset = 0;; offset += 500) {
        final res = await client.get(
            '/api/v1/inventory/stock?limit=500&offset=$offset',
            token: token);
        expect(res.status, 200, reason: res.text);
        final items = (res.data!['items'] as List).cast<Map>();
        if (items.isEmpty) break;
        stockRows += items.length;
        stockIds.addAll([for (final i in items) i['productId'] as String]);
        if (items.length < 500) break;
      }
      expect(stockRows, n);
      expect(stockIds.length, n, reason: 'تكرار/اقتطاع في الأرصدة');
    });

    test('الوحدة المسلسلة: استلام ثم بيع وتكرار السيريال مرفوض', () async {
      final token = await login();
      final created = await client.post('/api/v1/inventory/products',
          token: token,
          idempotencyKey: 'prd-s',
          body: {'name': 'أونو', 'trackSerials': true});
      final productId = created.data!['id'] as String;

      final received = await client.post('/api/v1/inventory/receipts',
          token: token,
          idempotencyKey: 'rcv-s',
          body: {
            'productId': productId,
            'serials': [
              {'serial': 'SN-1', 'mac': 'AA:BB:CC:DD:EE:01'}
            ],
            'unitCost': 5000,
            'source': 'purchase',
          });
      expect(received.status, 200, reason: received.text);
      expect((received.data!['items'] as List).first['unitCost'], 5000);

      final duplicate = await client.post('/api/v1/inventory/receipts',
          token: token,
          idempotencyKey: 'rcv-s2',
          body: {
            'productId': productId,
            'serials': [
              {'serial': 'SN-1'}
            ],
            'unitCost': 5000,
          });
      expect(duplicate.status, 409, reason: duplicate.text);

      final sale = await client.post('/api/v1/inventory/issues',
          token: token,
          idempotencyKey: 'iss-s',
          body: {'serial': 'SN-1', 'source': 'sale'});
      expect(sale.status, 200, reason: sale.text);
      expect(sale.data!['unitCost'], 5000);

      final units = await client
          .get('/api/v1/inventory/units?status=sold', token: token);
      expect(((units.data!['items'] as List).first as Map)['serial'], 'SN-1');
    });
  });

  group('فواتير المخزون عبر الـAPI', () {
    test('شراء نقدي ثم بيع ثم مرتجع وملخص تجارة', () async {
      final token = await login();
      final product = await client.post('/api/v1/inventory/products',
          token: token,
          idempotencyKey: 'inv-prd',
          body: {'name': 'راوتر', 'salePrice': 2000});
      final productId = product.data!['id'] as String;

      final purchase = await client.post(
          '/api/v1/inventory/purchase-invoices',
          token: token,
          idempotencyKey: 'inv-buy-1',
          body: {
            'items': [
              {'productId': productId, 'quantity': 10, 'unitPrice': 1000}
            ],
            'transport': 500,
            'discount': 100,
          });
      expect(purchase.status, 201, reason: purchase.text);
      final purchaseId = purchase.data!['invoiceId'] as String;
      final purchaseReplay = await client.post(
          '/api/v1/inventory/purchase-invoices',
          token: token,
          idempotencyKey: 'inv-buy-1',
          body: {
            'items': [
              {'productId': productId, 'quantity': 10, 'unitPrice': 1000}
            ],
            'transport': 500,
            'discount': 100,
          });
      expect(purchaseReplay.data!['invoiceId'], purchaseId);

      final sale = await client.post('/api/v1/inventory/sale-invoices',
          token: token,
          idempotencyKey: 'inv-sell-1',
          body: {
            'items': [
              {'productId': productId, 'quantity': 4, 'unitPrice': 2000}
            ],
            'discount': 200,
            'transport': 100,
          });
      expect(sale.status, 201, reason: sale.text);
      final saleId = sale.data!['invoiceId'] as String;
      final saleRow = (sale.data!['result'] as Map);
      expect(saleRow['profitMicro'], 3640000000);

      final detail =
          await client.get('/api/v1/inventory/invoices/$saleId', token: token);
      expect(detail.status, 200, reason: detail.text);
      expect(((detail.data!['items'] as List).first as Map)['quantity'], 4);

      final itemId = ((detail.data!['items'] as List).first as Map)['id'];
      final returned = await client.post(
          '/api/v1/inventory/invoices/$saleId/returns',
          token: token,
          idempotencyKey: 'inv-ret-1',
          body: {
            'items': [
              {'invoiceItemId': itemId, 'quantity': 2}
            ],
          });
      expect(returned.status, 200, reason: returned.text);
      expect((returned.data!['result'] as Map)['refundMicro'], 3900000000);

      final summary = await client.get('/api/v1/inventory/trade-summary',
          token: token);
      expect(summary.status, 200, reason: summary.text);
      expect(summary.data!['salesTotal'], 4000000000);

      final viewer = await pairViewer(token);
      final denied = await client.post(
          '/api/v1/inventory/sale-invoices',
          token: viewer,
          idempotencyKey: 'inv-v',
          body: {
            'items': [
              {'productId': productId, 'quantity': 1, 'unitPrice': 1}
            ],
          });
      expect(denied.status, 403);
    });

    test('الدفع الآجل: فاتورة ثم دفعة لاحقة ورفض الزيادة', () async {
      final token = await login();
      final product = await client.post('/api/v1/inventory/products',
          token: token,
          idempotencyKey: 'inv-credit-prd',
          body: {'name': 'كابل'});
      final productId = product.data!['id'] as String;
      final purchase = await client.post(
          '/api/v1/inventory/purchase-invoices',
          token: token,
          idempotencyKey: 'inv-credit-buy',
          body: {
            'paymentType': 'credit',
            'items': [
              {'productId': productId, 'quantity': 5, 'unitPrice': 1000}
            ],
          });
      expect(purchase.status, 201, reason: purchase.text);
      final id = purchase.data!['invoiceId'] as String;

      final pay = await client.post(
          '/api/v1/inventory/invoices/$id/payments',
          token: token,
          idempotencyKey: 'inv-credit-pay',
          body: {'amount': 2000});
      expect(pay.status, 200, reason: pay.text);
      final row = await client.get('/api/v1/inventory/invoices/$id', token: token);
      expect((row.data!['invoice'] as Map)['dueMicro'], 3000000000);

      final over = await client.post(
          '/api/v1/inventory/invoices/$id/payments',
          token: token,
          idempotencyKey: 'inv-credit-over',
          body: {'amount': 4000});
      expect(over.status, 409, reason: over.text);
    });

    test('أجور النقل الآجلة: عرضها ودفعها مرة واحدة', () async {
      final token = await login();
      final product = await client.post('/api/v1/inventory/products',
          token: token,
          idempotencyKey: 'inv-carry-prd',
          body: {'name': 'محول'});
      final purchase = await client.post('/api/v1/inventory/purchase-invoices',
          token: token,
          idempotencyKey: 'inv-carry-buy',
          body: {
            'items': [
              {'productId': product.data!['id'], 'quantity': 2, 'unitPrice': 1000}
            ],
            'transportMode': 'external',
            'charges': [
              {'kind': 'external_carrier', 'amount': 300, 'payment': 'credit'}
            ],
          });
      expect(purchase.status, 201, reason: purchase.text);
      final id = purchase.data!['invoiceId'] as String;
      final listed = await client.get('/api/v1/inventory/invoices/$id/charges',
          token: token);
      expect(listed.status, 200, reason: listed.text);
      final charge = (listed.data!['items'] as List).single as Map;
      final chargeId = charge['id'];

      for (var i = 0; i < 2; i++) {
        final paid = await client.post(
            '/api/v1/inventory/charges/$chargeId/payments',
            token: token,
            idempotencyKey: 'inv-carry-pay',
            body: {'amount': 300});
        expect(paid.status, 200, reason: paid.text);
      }
      final over = await client.post(
          '/api/v1/inventory/charges/$chargeId/payments',
          token: token,
          idempotencyKey: 'inv-carry-over',
          body: {'amount': 1});
      expect(over.status, 409, reason: over.text);
    });

    test('أنواع رسائل الواتساب: إيقاف نوع وموافقة محددة الأنواع', () async {
      final token = await login();
      final off = await client.put('/api/v1/messaging/types/debtReminder',
          token: token, idempotencyKey: 'type-off', body: {'enabled': false});
      expect(off.status, 200, reason: off.text);
      final list = await client.get('/api/v1/messaging/types', token: token);
      expect(
          (list.data!['items'] as List)
              .cast<Map>()
              .firstWhere((m) => m['eventType'] == 'debtReminder')['enabled'],
          false);
      final consent = await client.put('/api/v1/messaging/consent/C-1',
          token: token,
          idempotencyKey: 'consent-types',
          body: {
            'status': 'optedIn',
            'types': ['renewal']
          });
      expect(consent.status, 200, reason: consent.text);
      final read =
          await client.get('/api/v1/messaging/consent/C-1', token: token);
      expect(read.data!['types'], ['renewal']);
      final bad = await client.put('/api/v1/messaging/consent/C-1',
          token: token,
          idempotencyKey: 'consent-bad',
          body: {
            'status': 'optedIn',
            'types': ['nope']
          });
      expect(bad.status, 400);
    });

    test('رمز الإشعارات للجهاز نفسه، وكل كتابة ناجحة تُدقَّق باسم منفذها',
        () async {
      final token = await login();
      final registered = await client
          .put('/api/v1/push/token', token: token, body: {'token': 'fcm-test'});
      expect(registered.status, 200, reason: registered.text);
      final rows = await env.db.query('push_tokens');
      expect(rows.single['token'], 'fcm-test');

      final audit = await env.db.query('api_audit_log',
          where: "action = 'api.write' AND resource = 'PUT /api/v1/push/token'");
      expect(audit.single['actor'], rows.single['device_id']);
      // جسم الطلب لا يدخل السجل.
      expect('${audit.single}', isNot(contains('fcm-test')));

      await client.post('/api/v1/auth/logout', token: token);
      expect(await env.db.query('push_tokens'), isEmpty);
    });

    test('البحث عن الوحدة بالسيريال أو الماك أو باركود المنتج', () async {
      final token = await login();
      final product = await client.post('/api/v1/inventory/products',
          token: token,
          idempotencyKey: 'find-prd',
          body: {'name': 'راوتر', 'trackSerials': true, 'barcode': 'BC-77'});
      final received = await client.post('/api/v1/inventory/receipts',
          token: token,
          idempotencyKey: 'find-rcv',
          body: {
            'productId': product.data!['id'],
            'serials': [
              {'serial': 'FIND-001', 'mac': 'aa-bb-cc-11-22-33'}
            ],
            'unitCost': 1000,
          });
      expect(received.status, lessThan(300), reason: received.text);
      for (final q in ['FIND-0', 'CC:11:22', 'BC-77']) {
        final found = await client.get(
            '/api/v1/inventory/units?q=${Uri.encodeQueryComponent(q)}',
            token: token);
        final items = found.data!['items'] as List;
        expect(items, hasLength(1), reason: q);
        expect((items.single as Map)['mac'], 'AA:BB:CC:11:22:33');
      }
      final none =
          await client.get('/api/v1/inventory/units?q=zzz', token: token);
      expect(none.data!['items'], isEmpty);
    });

    test('الضمان عبر الـAPI بقفل إصدار', () async {
      final token = await login();
      final product = await client.post('/api/v1/inventory/products',
          token: token,
          idempotencyKey: 'inv-w-prd',
          body: {'name': 'أونو', 'trackSerials': true});
      final productId = product.data!['id'] as String;
      await client.post('/api/v1/inventory/receipts',
          token: token,
          idempotencyKey: 'inv-w-rcv',
          body: {
            'productId': productId,
            'serials': [
              {'serial': 'SN-W1'}
            ],
            'unitCost': 5000,
          });
      final claim = await client.post('/api/v1/inventory/warranty-claims',
          token: token,
          idempotencyKey: 'inv-w-claim',
          body: {'serial': 'SN-W1', 'note': 'عطل'});
      expect(claim.status, 201, reason: claim.text);
      final claimId = claim.data!['id'] as String;
      final resolved = await client.patch(
          '/api/v1/inventory/warranty-claims/$claimId',
          token: token,
          idempotencyKey: 'inv-w-resolve',
          body: {'status': 'repaired', 'expectedRevision': 0});
      expect(resolved.status, 200, reason: resolved.text);
      expect(resolved.data!['status'], 'repaired');
      final stale = await client.patch(
          '/api/v1/inventory/warranty-claims/$claimId',
          token: token,
          idempotencyKey: 'inv-w-stale',
          body: {'status': 'rejected', 'expectedRevision': 0});
      expect(stale.status, 409, reason: stale.text);
    });
  });
}

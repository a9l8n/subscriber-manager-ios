@Tags(['integration'])
library;

import 'dart:convert';
import 'dart:io';
import 'dart:math';

import 'package:flutter_test/flutter_test.dart';
import 'package:wakeel_app/data/finance/financial_dashboard.dart';
import 'package:wakeel_app/server/agent_identity.dart';
import 'package:wakeel_app/server/api_server.dart';
import 'package:wakeel_app/server/domain/domain_routes.dart';

import '../support/financial_fixtures.dart';
import '../support/relational_env.dart';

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

  setUp(() async {
    env = RelationalEnv();
    await env.setUp();
    now = DateTime.utc(2026, 1, 10, 12);
    server = MilanoApiServer(
      db: env.db,
      portalAuthenticator: _FakePortal(),
      clock: () => now,
      random: Random(7),
      extraRoutes: centralDomainRoutes(env.db, clock: () => now),
    );
    await server.start();
    client = _Client(server.baseUri);
  });

  tearDown(() async {
    client.close();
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

      final page = await client.get('/api/v1/subscribers?limit=2', token: token);
      expect(page.status, 200, reason: page.text);
      expect(page.data!['total'], 3);
      expect(page.data!['limit'], 2);
      expect((page.data!['items'] as List).length, 2);
      expect(((page.data!['items'] as List).first as Map)['id'], 'C1');

      final second =
          await client.get('/api/v1/subscribers?limit=2&offset=2', token: token);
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
      await env.db.insert('debt_mirror',
          {'subscription_id': 'S1', 'amount': 12000});
      await env.db.insert('debt_mirror',
          {'subscription_id': 'C1', 'amount': 3000});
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

      final res = await client
          .get('/api/v1/subscribers/C1/operations?limit=2', token: token);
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

      final res = await client
          .get('/api/v1/finance/summary?month=2026-01', token: token);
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

      final bad = await client
          .get('/api/v1/finance/summary?month=2026-13', token: token);
      expect(bad.status, 400);
      final badFormat =
          await client.get('/api/v1/finance/summary?month=x', token: token);
      expect(badFormat.status, 400);
    });

    test('الديون تُعرض صفوف ترحيل كما هي مع ربط المشترك إن وُجد', () async {
      await seed('portal_only');
      final token = await login();

      final res = await client.get('/api/v1/finance/debts?limit=1', token: token);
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
          await countRows('SELECT COUNT(*) AS n FROM transactions WHERE op_id = ?',
              [opId]),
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
          await countRows('SELECT COUNT(*) AS n FROM debt_operations WHERE op_key = ?',
              [opId]),
          1);
    });

    test('دور المشاهد: قراءة مسموحة وكتابة ممنوعة', () async {
      await seed('local_ledger');
      final ownerToken = await login();
      final viewerToken = await pairViewer(ownerToken);

      final read =
          await client.get('/api/v1/subscribers', token: viewerToken);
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

      final all = await client
          .get('/api/v1/finance/operations?limit=2', token: token);
      expect(all.status, 200, reason: all.text);
      expect(all.data!['total'], 5);
      expect((all.data!['items'] as List).length, 2);

      final income = await client
          .get('/api/v1/finance/operations?kind=payment', token: token);
      expect(income.data!['total'], 3);
      expect(
          (income.data!['items'] as List)
              .every((item) => (item as Map)['kind'] == 'payment'),
          isTrue);

      final forSubscriber = await client.get(
          '/api/v1/finance/operations?subscriberId=C1', token: token);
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
      expect(
          rows.map((row) => '${row['op_id']}'),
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

    test('دفتر المالك كتابةً: حركة ثم تسديد كامل، ولا تسديد بلا مستحق', () async {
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
          token: token,
          idempotencyKey: 'owner-4',
          body: {'full': true});
      expect(again.status, 409, reason: 'لا مستحق بعد التسوية الكاملة');
    });

    test('تحصيل الدين المؤرشف يستخدم لقطة التخصيص ويحفظ مرجع الدورة',
        () async {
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
      final target = await env.db.rawQuery(
          "SELECT row_uid FROM transactions WHERE id = 'T2'");
      final rowUid = '${target.first['row_uid']}';
      final before =
          await countRows('SELECT COUNT(*) AS n FROM transactions');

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

      final initial = await client
          .get('/api/v1/messaging/consent/C1', token: token);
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
          token: token,
          idempotencyKey: 'consent-3',
          body: {'status': 'maybe'});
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

      final pending = await client.get('/api/v1/messaging/outbox', token: token);
      expect(pending.data!['total'], 2);
      expect(pending.data!['pending'], true);
      final all = await client
          .get('/api/v1/messaging/outbox?pending=false', token: token);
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

    test('الإيقاف الطارئ وساعات الهدوء: حالة دائمة وتكرار لا يكتب مرتين', () async {
      final token = await login();

      final stop = await client.post('/api/v1/messaging/emergency-stop',
          token: token,
          idempotencyKey: 'stop-1',
          body: {'active': true, 'reason': 'اختبار'});
      expect(stop.status, 200, reason: stop.text);
      final stateAfterStop = (await client.get('/api/v1/messaging/state',
              token: token))
          .data!;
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
          token: token,
          idempotencyKey: 'stop-2',
          body: {'active': false});
      expect(clear.status, 200);
      final cleared =
          (await client.get('/api/v1/messaging/state', token: token)).data!;
      expect((cleared['emergencyStop'] as Map)['active'], false);
    });
  });
}

// إقفال الدورة على الـAPI مقابل `AppState.closeCycle` على نفس البيانات الاصطناعية.
@Tags(['integration'])
library;

import 'dart:convert';
import 'dart:io';
import 'dart:math';

import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:wakeel_app/data/import/relational_state_writer.dart';
import 'package:wakeel_app/server/agent_identity.dart';
import 'package:wakeel_app/server/api_server.dart';
import 'package:wakeel_app/server/domain/domain_routes.dart';
import 'package:wakeel_app/services/app_state.dart';
import 'package:wakeel_app/services/ftth_api.dart';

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

Map<String, dynamic> _tx(
        String id, String type, double amount, String customerId, String at) =>
    {
      'id': id,
      'type': type,
      'amount': amount,
      'customerId': customerId,
      'createdAt': at,
    };

/// مربوط بالمعرّف، وباسم المستخدم، وبالاسم وحده، وعميل بلا اشتراك، واشتراك
/// دينه في سجل البوابة فقط.
Map<String, dynamic> _state() => {
      'version': 1,
      'customers': [
        _customer('C1', portal: 'S1', name: 'أول', opening: 20000),
        _customer('C2', username: 'second', name: 'ثان', opening: 15000),
        _customer('C3', name: 'ثالث', opening: 9000),
        _customer('C4', name: 'رابع', opening: 7000),
      ],
      'transactions': [
        _tx('1', 'income', 5000, 'C1', '2026-01-10T10:00:00+03:00'),
        _tx('2', 'charge', 30000, 'C2', '2026-02-05T09:30:00+03:00'),
        _tx('3', 'expense', 2000, '', '2026-02-06T09:30:00+03:00'),
      ],
      'closedPeriods': <Map<String, dynamic>>[],
      'settings': {
        'ftthDebtBase': {
          'S5': {'b': 11000, 'c': 0}
        },
        'ftthDebts': {'S5': 11000},
      },
    };

final List<Map<String, dynamic>> _subs = [
  for (final (id, username, name) in [
    ('S1', 'first', 'أول'),
    ('S2', 'second', 'ثان بالبوابة'),
    ('S3', 'third', 'ثالث'),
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
  // ربط الاختبار يحجب HTTP؛ السيرفر هنا محلي على loopback.
  setUpAll(() => HttpOverrides.global = null);
  late RelationalEnv env;
  late MilanoApiServer server;
  late AppState app;
  late HttpClient http_;
  late String token;
  var keys = 0;

  Future<({int status, Map<String, dynamic> json})> call(
      String method, String path,
      {Object? body, String? key}) async {
    final request = await http_.openUrl(method, server.baseUri.resolve(path));
    request.headers.set('authorization', 'Bearer $token');
    if (key != null) request.headers.set('idempotency-key', key);
    if (body != null) {
      request.headers.contentType = ContentType.json;
      request.write(jsonEncode(body));
    }
    final response = await request.close();
    return (
      status: response.statusCode,
      json: jsonDecode(await utf8.decoder.bind(response).join())
          as Map<String, dynamic>
    );
  }

  Future<Map<String, dynamic>> data(String path) async {
    final res = await call('GET', path);
    expect(res.status, 200, reason: '${res.json}');
    return res.json['data'] as Map<String, dynamic>;
  }

  setUp(() async {
    env = RelationalEnv();
    await env.setUp();
    app = AppState.forTest(
      api: FtthApi(client: MockClient((_) async => http.Response('{}', 404))),
      dbName: 'cycle_${DateTime.now().microsecondsSinceEpoch}_${keys++}.db',
    );
    app.notifier = (id, title, body, {String payload = ''}) async {};
    await app.loadLocal();
    await app.importBackup(_state(), merge: false);
    app.subs = _subs;
    await env.db.transaction((txn) => const RelationalStateWriter()
        .write(txn, app.exportBackup(), sourceFingerprint: 'cycle'));

    server = MilanoApiServer(
      db: env.db,
      portalAuthenticator: _Portal(),
      random: Random(3),
      extraRoutes: centralDomainRoutes(env.db),
    );
    await server.start();
    http_ = HttpClient();
    token = '';
    final login = await call('POST', '/api/v1/auth/login', body: {
      'username': 'a',
      'password': 'b',
      'deviceName': 'اختبار',
      'platform': 'test',
    });
    token = (login.json['data'] as Map)['token'] as String;
  });

  tearDown(() async {
    http_.close(force: true);
    await server.close();
    await env.tearDown();
  });

  Future<void> syncPortal() async {
    for (final item in _subs) {
      await env.db.insert('portal_subscriptions', {
        'subscription_id': (item['self'] as Map)['id'],
        'username': item['username'],
        'raw_json': jsonEncode(item),
      });
    }
  }

  Map<String, double> byId(Iterable<dynamic> rows) => {
        for (final row in rows)
          '${(row as Map)['id']}': (row['debt'] as num).toDouble()
      };

  test('قائمة المدينين تطابق التطبيق بكل أنواع الربط', () async {
    await syncPortal();

    final result = await data('/api/v1/finance/debtors');

    final expected = byId(app.currentDebtors());
    expect(expected.keys, containsAll(['S1', 'S2', 'S5', 'local:C4']));
    // المربوط بالاسم وحده لا يُنسب دينه لاشتراك ولا يظهر كعميل منفصل.
    expect(expected.keys, isNot(contains('local:C3')));
    expect(byId(result['items'] as List), expected);
  });

  test('الإقفال يسجل نفس ملخص التطبيق ومدينيه ولقطة عملياته', () async {
    await syncPortal();
    final preview = await data('/api/v1/finance/cycle');
    final body = {
      'expectedFrom': preview['from'],
      'ownerDue': 100000,
      'ownerPaid': 40000,
      'note': 'إقفال اختبار',
    };

    final res = await call('POST', '/api/v1/finance/cycles/close',
        body: body, key: 'close-1');
    expect(res.status, 200, reason: '${res.json}');
    await app.closeCycle(
        ownerDue: 100000, ownerPaid: 40000, note: 'إقفال اختبار');

    final expected = app.closedPeriods.last;
    final listed = await data('/api/v1/finance/cycles');
    final period = (listed['items'] as List).single as Map;
    for (final key in const [
      'month',
      'cycleFrom',
      'collected',
      'priorDebtCollected',
      'expenses',
      'portalFunding',
      'activationCosts',
      'activations',
      'activationsAmount',
      'netCashFlow',
      'subscriptionNetFlow',
      'ownerDue',
      'ownerPaid',
      'debtTotal',
      'note',
    ]) {
      expect(period[key], expected[key], reason: key);
    }
    expect(period['id'], expected['id']);

    final detail = await data(
        '/api/v1/finance/cycles/${Uri.encodeComponent('${period['id']}')}');
    expect(byId(detail['debtors'] as List), byId(expected['debtors'] as List));
    final uids = await env.db.query('closed_period_uids');
    expect({for (final u in uids) '${u['uid']}'},
        {for (final u in expected['uids'] as List) '$u'});

    // الدورة الجديدة تبدأ من لحظة الإقفال ولا تحمل عمليات سابقة.
    final next = await data('/api/v1/finance/cycle');
    expect(next['from'], period['cycleTo']);
    expect((next['closing'] as Map)['netCashFlow'], 0);

    final replay = await call('POST', '/api/v1/finance/cycles/close',
        body: body, key: 'close-1');
    expect(replay.status, 200, reason: '${replay.json}');
    expect(await env.db.query('closed_periods'), hasLength(1));

    final stale = await call('POST', '/api/v1/finance/cycles/close',
        body: body, key: 'close-2');
    expect((stale.json['error'] as Map)['code'], 'cycle_changed');
    final empty = await call('POST', '/api/v1/finance/cycles/close',
        body: {...body, 'expectedFrom': next['from']}, key: 'close-3');
    expect((empty.json['error'] as Map)['code'], 'cycle_empty');
  });

  test('لا إقفال قبل مزامنة البوابة ما دام لسجلها رصيد', () async {
    final preview = await data('/api/v1/finance/cycle');

    final res = await call('POST', '/api/v1/finance/cycles/close',
        body: {
          'expectedFrom': preview['from'],
          'ownerDue': 0,
          'ownerPaid': 0,
        },
        key: 'close-4');

    expect((res.json['error'] as Map)['code'], 'portal_not_synced');
    expect(await env.db.query('closed_periods'), isEmpty);
  });
}

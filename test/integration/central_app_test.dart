// الوضع المركزي في AppState: الشاشات الحالية تقرأ لقطة السيرفر وتكتب عبره فقط،
// ونتائجها تطابق التطبيق المحلي على نفس البيانات الاصطناعية.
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
import 'package:wakeel_app/data/crypto/key_manager.dart';
import 'package:wakeel_app/server/agent_identity.dart';
import 'package:wakeel_app/server/api_server.dart';
import 'package:wakeel_app/server/domain/domain_routes.dart';
import 'package:wakeel_app/services/app_state.dart';
import 'package:wakeel_app/services/central/central_api_client.dart';
import 'package:wakeel_app/services/central/central_app_ops.dart';
import 'package:wakeel_app/services/central/central_read_cache.dart';
import 'package:wakeel_app/services/central/central_repositories.dart';
import 'package:wakeel_app/services/central/central_workspace.dart';
import 'package:wakeel_app/services/central/central_session.dart';
import 'package:wakeel_app/services/finance/finance_time.dart';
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
  // ربط الاختبار يحجب HTTP؛ السيرفر هنا محلي على loopback.
  setUpAll(() => HttpOverrides.global = null);
  late RelationalEnv env;
  late MilanoApiServer server;
  late AppState local; // التطبيق المحلي المرجعي
  late AppState app; // التطبيق في الوضع المركزي
  late CentralRepositories repos;
  var names = 0;

  AppState fresh() => AppState.forTest(
        api: FtthApi(client: MockClient((_) async => http.Response('{}', 404))),
        dbName: 'central_${DateTime.now().microsecondsSinceEpoch}_${names++}.db',
      )..notifier = (id, title, body, {String payload = ''}) async {};

  setUp(() async {
    SharedPreferences.setMockInitialValues({});
    AppState.centralAdopted = false; // حالة ساكنة: لا تتسرب بين الاختبارات
    env = RelationalEnv();
    await env.setUp();
    local = fresh();
    await local.loadLocal();
    await local.importBackup(_state(), merge: false);
    local.subs = _subs;
    await local.addOwnerEntry(
        kind: 'capitalIn', amount: 100000, date: '2026-01-05', opId: 'o1');
    await env.db.transaction((txn) => const RelationalStateWriter()
        .write(txn, local.exportBackup(), sourceFingerprint: 'central'));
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
    final store = MemorySessionStore();
    final client = CentralApiClient(
        config: CentralApiConfig([server.baseUri]), tokens: store);
    repos = CentralRepositories(client: client, store: store);
    await repos.session
        .login(username: 'a', password: 'b', deviceName: 'اختبار');
    app = fresh();
    await app.attachCentral(CentralAppOps(repos));
    // الاختبار يشغّل التطبيق المحلي المرجعي بجانب المركزي: الاعتماد الساكن يُرفع هنا فقط.
    AppState.centralAdopted = false;
  });

  tearDown(() async {
    AppState.centralAdopted = false;
    await server.close();
    await env.tearDown();
  });

  double debt(AppState a, String id, String user) =>
      a.debtFor(id, username: user);

  test('القراءة: ديون المشتركين والمدينون والملخص كالتطبيق المحلي', () async {
    expect(app.centralMode, isTrue);
    for (final (id, user) in [('S1', 'first'), ('S2', 'second'), ('S5', 'fifth')]) {
      expect(debt(app, id, user), debt(local, id, user), reason: id);
    }
    expect(app.totalDebt, local.totalDebt);
    expect([for (final d in app.currentDebtors()) '${d['id']}:${d['debt']}'],
        [for (final d in local.currentDebtors()) '${d['id']}:${d['debt']}']);
    expect(app.ownerSummary.totalDue, local.ownerSummary.totalDue);
    final range = FinRange.monthOf('2026-01');
    expect(app.finance.summarize(range).payments,
        local.finance.summarize(range).payments);
    expect(app.subs, hasLength(3));
    expect(app.settings['themeMode'], 'dark');
  });

  test('تسديد وإضافة دين وتفعيل بدين: السيرفر ثم العرض', () async {
    await app.addPayment('S1', 3000, opId: 'p1', expectedDebt: 15000);
    await local.addPayment('S1', 3000, opId: 'p1', expectedDebt: 15000);
    await app.addDebt('S5', 4000, opId: 'd1', note: 'دين');
    await local.addDebt('S5', 4000, opId: 'd1', note: 'دين');
    await app.addPayment('S5', 1000, opId: 'p2');
    await local.addPayment('S5', 1000, opId: 'p2');

    expect((await env.db.query('transactions')).length, 4);
    for (final (id, user) in [('S1', 'first'), ('S5', 'fifth')]) {
      expect(debt(app, id, user), debt(local, id, user), reason: id);
    }
    // تكرار بالمعرّف نفسه لا يضاعف.
    await app.addPayment('S1', 3000, opId: 'p1', expectedDebt: 15000);
    expect((await env.db.query('transactions')).length, 4);
    // دين متغيّر عن المعروض يُرفض.
    await expectLater(
        app.addPayment('S1', 100, opId: 'p3', expectedDebt: 999),
        throwsA(isA<StateError>()));
  });

  test('المصروف والراجع وإلغاؤهما والمالك وإقفال الدورة', () async {
    await app.addExpense(category: 'نقل', amount: 7000, opId: 'e1');
    await app.addRebate(amount: 12000, forMonth: '2026-01', opId: 'r1');
    expect(app.transactions.where((t) => t['type'] == 'expense'), hasLength(1));

    await app.deleteExpense(
        app.transactions.firstWhere((t) => t['type'] == 'expense'));
    final summary = app.finance.summarize(FinRange.monthOf(
        BaghdadTime.monthKey(BaghdadTime.nowWall())));
    expect(summary.expenses, 0);

    await app.addOwnerEntry(
        kind: 'withdrawal', amount: 20000, date: '2026-01-06', opId: 'o2');
    expect(app.ownerSummary.totalDue, 80000);
    final left = await app.payOwnerAccount(amount: 30000, opId: 'o3');
    expect(left, 50000);
    await app.voidOwnerEntry(
        '${app.ownerEntries.firstWhere((e) => e['kind'] == 'withdrawal')['id']}',
        'خطأ');
    expect(app.ownerSummary.totalDue, 70000);

    final owner = app.ownerSummary.totalDue;
    await app.closeCycle(ownerDue: owner, ownerPaid: 0, opId: 'close1');
    expect(app.closedPeriods, hasLength(1));
  });

  test('انقطاع السيرفر: لا كتابة مالية ولا أثر', () async {
    await server.close();
    final before = (await env.db.query('transactions')).length;
    await expectLater(
        app.addPayment('S1', 1000, opId: 'x1'),
        throwsA(isA<StateError>().having(
            (e) => e.message, 'message', contains('السيرفر المركزي'))));
    await expectLater(
        app.addExpense(category: 'نقل', amount: 5, opId: 'x2'),
        throwsA(isA<StateError>()));
    expect((await env.db.query('transactions')).length, before);
    // آخر لقطة تبقى للعرض.
    expect(app.debtFor('S1', username: 'first'), 15000);
  });

  test('الإعدادات: المشترك للسيرفر، وتفضيلات الجهاز محلية، والأخرى ممنوعة',
      () async {
    await app.setSetting('themeMode', 'light');
    expect(app.settings['themeMode'], 'light');
    expect(
        jsonDecode((await SharedPreferences.getInstance())
            .getString('milanoDevicePrefsV1')!)['themeMode'],
        'light');
    expect(await env.db.query('settings', where: "key = 'themeMode'"),
        [isA<Map>()],
        reason: 'قيمة السيرفر الأصلية لم تُمَسّ');
    expect((await env.db.query('settings', where: "key = 'themeMode'"))
            .single['value_json'],
        '"dark"');

    await app.setSetting('officeName', 'مكتب');
    expect(
        (await env.db.query('settings', where: "key = 'officeName'"))
            .single['value_json'],
        '"مكتب"');
    await expectLater(app.deleteSubscriberData('S1'), throwsA(isA<StateError>()));
    // ما لا يعرفه الجهاز يبقى محلياً ولا يصل السيرفر.
    await app.setSetting('debtRingBase', 5);
    expect(await env.db.query('settings', where: "key = 'debtRingBase'"), isEmpty);
  });

  test('تسوية الرصيد الدائن وتعديل الدين ووعد التسديد', () async {
    await app.setDebt('local:C3', 4000, opId: 'adj1');
    expect(app.debtForCustomer(app.customers.firstWhere((c) => c['id'] == 'C3')),
        4000);
    await app.setPromise('S1', 'أول', DateTime(2026, 12, 20));
    expect(app.promiseFor('S1'), DateTime(2026, 12, 20));
    await app.setPromise('S1', 'أول', null);
    expect(app.promiseFor('S1'), isNull);
  });

  test('المخبأ المشفّر: عرض قديم عند الانقطاع ومنع الكتابة ثم تعافٍ', () async {
    final dir = await Directory.systemTemp.createTemp('central_cache_');
    addTearDown(() => dir.delete(recursive: true));
    final store = MemorySessionStore();
    final client = CentralApiClient(
        config: CentralApiConfig([server.baseUri]), tokens: store);
    final cached = CentralRepositories(
        client: client,
        store: store,
        cache: CentralReadCache(directory: dir, keys: MemoryKeyManager()));
    await cached.session
        .login(username: 'a', password: 'b', deviceName: 'مخبأ');
    final view = fresh();
    await view.attachCentral(CentralAppOps(cached));
    expect(view.centralStale, isFalse);
    final before = view.debtFor('S1', username: 'first');

    // لا نص واضح على القرص.
    for (final f in dir.listSync().whereType<File>()) {
      expect(utf8.decode(f.readAsBytesSync(), allowMalformed: true),
          isNot(contains('first')));
    }

    final uri = server.baseUri;
    await server.close();
    // جهاز آخر يبدأ والسيرفر متوقف: يعرض من المخبأ ويُعلم أنه قديم.
    final other = fresh();
    await other.attachCentral(CentralAppOps(cached));
    expect(other.centralStale, isTrue);
    expect(other.debtFor('S1', username: 'first'), before);
    await expectLater(
        other.addPayment('S1', 100, opId: 'stale1'), throwsA(isA<StateError>()));
    // التحديث الدوري يعلّم القديم أيضاً.
    expect(await view.refreshCentral(), isFalse);
    expect(view.centralStale, isTrue);
    expect((await env.db.query('transactions')).length, 1);
    expect(uri, isNotNull);
  });

  test('المخزون عبر مساحة العمل: كتابة بمعرّف، قراءة من المخبأ، منع عند الانقطاع',
      () async {
    final dir = await Directory.systemTemp.createTemp('ws_cache_');
    addTearDown(() => dir.delete(recursive: true));
    final store = MemorySessionStore();
    final client = CentralApiClient(
        config: CentralApiConfig([server.baseUri]), tokens: store);
    final r = CentralRepositories(
        client: client,
        store: store,
        cache: CentralReadCache(directory: dir, keys: MemoryKeyManager()));
    await r.session.login(username: 'a', password: 'b', deviceName: 'م');
    final space = CentralWorkspace(r);
    final inv = CentralInventory(space);

    final made = await inv.createProduct(
        {'name': 'راوتر', 'salePrice': 50000}, opId: 'prod1');
    await inv.createProduct({'name': 'راوتر', 'salePrice': 50000}, opId: 'prod1');
    expect(await inv.products(), hasLength(1));
    final id = '${(made['product'] ?? made)['id']}';
    await inv.receive({'productId': id, 'quantity': 10, 'unitCost': 30000},
        opId: 'rec1');
    await inv.count({'productId': id, 'countedQuantity': 9, 'note': 'جرد'},
        opId: 'cnt1');
    final stock = await inv.stock();
    expect(stock.single['quantity'], 9);
    expect(space.stale, isFalse);

    await server.close();
    final offline = await inv.stock();
    expect(offline.single['quantity'], 9);
    expect(space.stale, isTrue);
    await expectLater(
        inv.receive({'productId': id, 'quantity': 1, 'unitCost': 1}, opId: 'rec2'),
        throwsA(isA<StateError>()));
  });
}

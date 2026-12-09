// اعتماد الوضع المركزي: ترقية فوق نسخة محلية قديمة، ترحيل بلا فقد ولا ازدواج،
// وبعد الاعتماد لا عودة للعمل المحلي (فصل الاقتران/انقطاع) مع بقاء القديم كما هو.
@Tags(['integration'])
library;

import 'dart:convert';
import 'dart:io';
import 'dart:math';

import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:sqflite_common/sqflite.dart';
import 'package:wakeel_app/data/crypto/key_manager.dart';
import 'package:wakeel_app/data/import/relational_state_writer.dart';
import 'package:wakeel_app/server/agent_identity.dart';
import 'package:wakeel_app/server/api_server.dart';
import 'package:wakeel_app/server/domain/domain_routes.dart';
import 'package:wakeel_app/services/app_state.dart';
import 'package:wakeel_app/services/central/central_api_client.dart';
import 'package:wakeel_app/services/central/central_app_ops.dart';
import 'package:wakeel_app/services/central/central_read_cache.dart';
import 'package:wakeel_app/services/central/central_repositories.dart';
import 'package:wakeel_app/services/central/central_session.dart';
import 'package:wakeel_app/services/ftth_api.dart';

import '../support/relational_env.dart';

class _Portal implements PortalAuthenticator {
  @override
  Future<AgentIdentity> authenticate(
          {required String username, required String password}) async =>
      const AgentIdentity(
          portalAccountId: 'P-1', agentName: 'وكيل اصطناعي', partnerId: '1');
}

Map<String, dynamic> _legacy() => {
      'version': 1,
      'customers': [
        {
          'id': 'C1',
          'portalSubscriptionId': 'S1',
          'username': 'first',
          'name': 'أول',
          'openingDebt': 20000,
          'ledgerV': 1,
          'debt': 20000
        },
        {
          'id': 'C2',
          'username': 'second',
          'name': 'ثان',
          'openingDebt': 8000,
          'ledgerV': 1,
          'debt': 8000
        },
      ],
      'transactions': [
        {
          'id': '1',
          'type': 'income',
          'amount': 5000,
          'customerId': 'C1',
          'createdAt': '2026-01-10T10:00:00+03:00'
        },
        {
          'id': '2',
          'type': 'income',
          'amount': 1000,
          'customerId': 'C2',
          'createdAt': '2026-01-11T10:00:00+03:00'
        },
      ],
      'closedPeriods': <Map<String, dynamic>>[],
      'settings': {'themeMode': 'dark'},
    };

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  setUpAll(() => HttpOverrides.global = null);
  late RelationalEnv env;
  late MilanoApiServer server;
  var seq = 0;
  late String legacyDb;

  AppState app(String name) => AppState.forTest(
        api: FtthApi(client: MockClient((_) async => http.Response('{}', 404))),
        dbName: name,
      )..notifier = (id, title, body, {String payload = ''}) async {};

  Future<String> rawLocalRow(String name) async {
    final dir = await databaseFactory.getDatabasesPath();
    final db = await databaseFactory.openDatabase(
        '$dir${Platform.pathSeparator}$name',
        options: OpenDatabaseOptions(readOnly: true));
    try {
      final rows = await db.query('app_state', where: "id = 'app'");
      return rows.isEmpty ? '' : '${rows.first['json']}';
    } finally {
      await db.close();
    }
  }

  Future<CentralRepositories> connect(Directory cacheDir) async {
    final store = MemorySessionStore();
    final client = CentralApiClient(
        config: CentralApiConfig([server.baseUri]), tokens: store);
    final repos = CentralRepositories(
        client: client,
        store: store,
        cache: CentralReadCache(directory: cacheDir, keys: MemoryKeyManager()));
    await repos.session.login(username: 'a', password: 'b', deviceName: 'جهاز');
    return repos;
  }

  setUp(() async {
    SharedPreferences.setMockInitialValues({});
    AppState.centralAdopted = false;
    env = RelationalEnv();
    await env.setUp();
    legacyDb = 'legacy_${DateTime.now().microsecondsSinceEpoch}_${seq++}.db';
  });

  tearDown(() async {
    AppState.centralAdopted = false;
    try {
      await server.close();
    } catch (_) {}
    await env.tearDown();
  });

  Future<void> startServer() async {
    server = MilanoApiServer(
      db: env.db,
      portalAuthenticator: _Portal(),
      random: Random(5),
      extraRoutes: centralDomainRoutes(env.db),
    );
    await server.start();
  }

  Future<int> serverTxCount() async =>
      (await env.db.query('transactions')).length;

  test('ترحيل القديم: لا فقد ولا ازدواج عند التكرار، والجهاز يطابق القديم',
      () async {
    final old = app(legacyDb);
    await old.loadLocal();
    await old.importBackup(_legacy(), merge: false);
    final state = old.exportBackup();

    Future<void> migrate() => env.db.transaction((txn) =>
        const RelationalStateWriter()
            .write(txn, state, sourceFingerprint: 'legacy-iphone'));
    await migrate();
    final once = await serverTxCount();
    expect(once, 2, reason: 'كل حركة قديمة وصلت مرة واحدة');
    await migrate(); // إعادة الترحيل (انقطاع/إعادة تشغيل)
    expect(await serverTxCount(), once, reason: 'لا ازدواج');
    expect((await env.db.query('subscribers')).length, 2);

    await startServer();
    final dir = await Directory.systemTemp.createTemp('adopt_cache_');
    addTearDown(() => dir.delete(recursive: true));
    final repos = await connect(dir);
    final central = app('unused_${seq++}.db');
    await central.attachCentral(CentralAppOps(repos));
    for (final (id, user) in [('C1', 'first'), ('C2', 'second')]) {
      expect(central.debtFor('local:$id', username: user),
          old.debtFor('local:$id', username: user),
          reason: id);
    }
    expect(central.totalDebt, old.totalDebt);
  });

  test('ترقية فوق نسخة قديمة: القاعدة المحلية تبقى بايتاً ببايت بعد الاعتماد',
      () async {
    final old = app(legacyDb);
    await old.loadLocal();
    await old.importBackup(_legacy(), merge: false);
    await env.db.transaction((txn) => const RelationalStateWriter()
        .write(txn, old.exportBackup(), sourceFingerprint: 'legacy'));
    final before = await rawLocalRow(legacyDb);
    expect(before, isNotEmpty);

    await startServer();
    final dir = await Directory.systemTemp.createTemp('adopt_cache2_');
    addTearDown(() => dir.delete(recursive: true));
    final repos = await connect(dir);

    // النسخة الجديدة: أول اقتران ناجح يعتمد الوضع المركزي.
    final upgraded = app(legacyDb);
    await upgraded.attachCentral(CentralAppOps(repos));
    expect(AppState.centralAdopted, isTrue);
    expect((await SharedPreferences.getInstance()).getBool(AppState.adoptedKey),
        isTrue);
    await upgraded.addPayment('local:C1', 1000, opId: 'p-up');
    expect(await rawLocalRow(legacyDb), before,
        reason: 'لا كتابة على قاعدة الجهاز القديمة');
    expect(await serverTxCount(), 3);

    // فصل الاقتران: لا عودة للمحلي، لا كتابة، والقديم كما هو.
    upgraded.detachCentral();
    expect(upgraded.centralMode, isTrue);
    await expectLater(
        upgraded.addPayment('local:C1', 10, opId: 'p-after'),
        throwsA(isA<StateError>().having(
            (e) => e.message, 'm', contains('غير مقترن'))));
    await expectLater(upgraded.addExpense(category: 'نقل', amount: 5, opId: 'e1'),
        throwsA(isA<StateError>()));
    await expectLater(upgraded.importBackup(_legacy(), merge: false),
        throwsA(isA<StateError>()));
    expect(await serverTxCount(), 3);

    // إعادة تشغيل التطبيق بعد الاعتماد وبلا اقتران: يبقى مختوماً.
    AppState.centralAdopted = false;
    await AppState.loadAdoption();
    expect(AppState.centralAdopted, isTrue);
    final restarted = app(legacyDb);
    await restarted.loadLocal();
    expect(restarted.customers, isEmpty, reason: 'لا عرض لبيانات محلية مستقلة');
    await expectLater(restarted.addDebt('local:C1', 100, opId: 'd-after'),
        throwsA(isA<StateError>()));
    expect(await rawLocalRow(legacyDb), before);
  });

  test('انقطاع السيرفر بعد الاعتماد: قراءة من المخبأ فقط بلا كتابة', () async {
    await env.db.transaction((txn) => const RelationalStateWriter()
        .write(txn, _legacy(), sourceFingerprint: 'legacy'));
    await startServer();
    final dir = await Directory.systemTemp.createTemp('adopt_cache3_');
    addTearDown(() => dir.delete(recursive: true));
    final repos = await connect(dir);
    final online = app('o_${seq++}.db');
    await online.attachCentral(CentralAppOps(repos));
    final debt = online.debtFor('local:C1', username: 'first');
    await server.close();

    final offline = app('f_${seq++}.db');
    await offline.attachCentral(CentralAppOps(repos), tolerateOffline: true);
    expect(offline.centralStale, isTrue);
    expect(offline.debtFor('local:C1', username: 'first'), debt);
    await expectLater(offline.addPayment('local:C1', 1, opId: 'x'),
        throwsA(isA<StateError>()));
    expect(jsonEncode(offline.customers).contains('أول'), isTrue);
  });
}

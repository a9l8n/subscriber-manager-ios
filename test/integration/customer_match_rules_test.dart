// قواعد صحة ربط المشترك بالعميل المحلي — مستقلة عن الخوارزمية القديمة.
// الهدف المالي: لا يُسنَد دين أو تسديد أو تفعيل لعميل محلي هويته غير مؤكدة، ولا تندمج هويات عند دمج النسخ.
@Tags(['integration'])
library;

import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:intl/date_symbol_data_local.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';
import 'package:wakeel_app/services/app_state.dart';
import 'package:wakeel_app/services/ftth_api.dart';

int _n = 0;
Future<AppState> _open(List<Map<String, dynamic>> customers,
    {List<Map<String, dynamic>> subs = const []}) async {
  final name = 'rules_${DateTime.now().microsecondsSinceEpoch}_${_n++}.db';
  final db = await openDatabase('${await getDatabasesPath()}/$name', version: 1);
  await db.execute(
      'CREATE TABLE IF NOT EXISTS app_state (id TEXT PRIMARY KEY, json TEXT NOT NULL, updated_at TEXT NOT NULL)');
  await db.insert('app_state', {
    'id': 'app',
    'json': jsonEncode({
      'customers': customers,
      'transactions': [],
      'closedPeriods': [],
      'settings': <String, dynamic>{},
    }),
    'updated_at': DateTime.now().toUtc().toIso8601String(),
  });
  await db.close();
  final s = AppState.forTest(
      api: FtthApi(client: MockClient((r) async => http.Response('{}', 404))),
      dbName: name);
  s.notifier = (id, t, b, {String payload = ''}) async {};
  await s.loadLocal();
  s.subs = subs;
  return s;
}

Map<String, dynamic> _sub(String id, String user, String name) => {
      'self': {'id': id},
      'username': user,
      'customer': {'id': 'c$id', 'displayValue': name},
      'status': 'Active',
    };

int _txFor(AppState s, String cid) =>
    s.transactions.where((t) => '${t['customerId']}' == cid).length;

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  setUpAll(() async {
    await initializeDateFormatting('en');
    sqfliteFfiInit();
    databaseFactory = databaseFactoryFfi;
  });

  group('القيم الفارغة وnull ليست مفاتيح', () {
    test('اشتراك بلا مستخدم واسم لا يُربط بعميل بلا مستخدم واسم', () async {
      final s = await _open([
        {'id': 'n1', 'debt': 5000}
      ]);
      expect(s.debugMatch({'self': {'id': 'p1'}, 'username': ''}), isNull);
      expect(s.debugMatch({'self': {'id': 'p1'}}), isNull);
      expect(s.debugMatchConfirmed({'self': {'id': 'p1'}, 'username': null}), isNull);
    });

    test("النص 'null' المخزّن والمسافات ليست هوية", () async {
      final s = await _open([
        {'id': 'n2', 'username': 'null', 'name': ' ', 'portalSubscriptionId': '  '}
      ]);
      expect(s.debugMatch({'self': {'id': ''}, 'username': 'null'}), isNull);
      expect(s.debugMatch({'self': {'id': '  '}, 'customer': {'displayValue': ''}}), isNull);
      expect(s.debugMatch({'self': {'id': 'local:'}}), isNull);
      expect(s.debugMatch({'self': {'id': 'local:null'}}), isNull);
    });

    test('تسديد لمشترك بلا تطابق لا يذهب لعميل بلا هوية', () async {
      final s = await _open([
        {'id': 'n1', 'debt': 0}
      ]);
      await s.addPayment('p1', 2000, username: '');
      expect(_txFor(s, 'n1'), 0, reason: 'التسديد لا يُسجَّل على عميل بلا هوية');
    });
  });

  group('الربط المؤكد فقط للعمليات المالية', () {
    test('الاسم وحده: يظهر للعرض لكن ليس مؤكداً، ويظهر بقائمة المراجعة', () async {
      final s = await _open([
        {'id': 'z', 'name': 'زيد'}
      ], subs: [
        _sub('p5', 'u5', 'زيد')
      ]);
      final row = s.subs.first;
      expect(s.debugMatch(row)?['id'], 'z');
      expect(s.debugMatchConfirmed(row), isNull);
      expect(s.identityReview.map((r) => r.id), contains('p5'));
    });

    test('تفعيل بدين لمشترك مربوط بالاسم فقط يُسجَّل على الاشتراك لا على العميل', () async {
      final s = await _open([
        {'id': 'z', 'name': 'زيد'}
      ], subs: [
        _sub('p5', 'u5', 'زيد')
      ]);
      await s.recordActivation(subscription: s.subs.first, onDebt: true, amount: 35000);
      expect(_txFor(s, 'z'), 0);
      expect(_txFor(s, 'p5'), 1);
    });

    test('دين وتسديد بالمعرّف أو اسم المستخدم يُسجَّلان على العميل الصحيح', () async {
      final s = await _open([
        {'id': 'a', 'portalSubscriptionId': 'p1', 'name': 'علي'},
        {'id': 'b', 'username': 'U2', 'name': 'حسن'},
      ]);
      await s.addDebt('p1', 1000);
      await s.addPayment('p9', 500, username: 'u2');
      expect(_txFor(s, 'a'), 1);
      expect(_txFor(s, 'b'), 1);
    });

    test('معرّف بوابة مكرر لعميلين: لا ربط ولا إسناد، ويظهر بالمراجعة', () async {
      final s = await _open([
        {'id': 'a', 'portalSubscriptionId': 'p1', 'name': 'علي'},
        {'id': 'b', 'portalSubscriptionId': 'p1', 'name': 'حسن'},
      ], subs: [
        _sub('p1', 'u1', 'علي')
      ]);
      expect(s.debugMatchConfirmed({'self': {'id': 'p1'}, 'username': 'u1'}), isNull);
      await s.addDebt('p1', 1000);
      expect(_txFor(s, 'a') + _txFor(s, 'b'), 0);
      expect(s.identityReview.map((r) => r.id), contains('p1'));
    });

    test('قائمة المراجعة لا تغيّر أي رصيد', () async {
      final s = await _open([
        {'id': 'z', 'name': 'زيد'}
      ], subs: [
        _sub('p5', 'u5', 'زيد')
      ]);
      await s.addDebt('p5', 3000, username: 'u5');
      final before = s.debtFor('p5', username: 'u5');
      final txBefore = s.transactions.length;
      s.identityReview;
      expect(s.debtFor('p5', username: 'u5'), before);
      expect(s.transactions.length, txBefore);
    });
  });

  group('حماية تقادم الفهرس', () {
    test('تعديل عنصر في مكانه لا يُرجع العميل بمفتاحه القديم', () async {
      final s = await _open([
        {'id': 'a', 'portalSubscriptionId': 'p1', 'name': 'علي'},
      ]);
      expect(s.debugMatch({'self': {'id': 'p1'}})?['id'], 'a');
      ((s.localState['customers'] as List).first as Map)['portalSubscriptionId'] = 'p2';
      expect(s.debugMatch({'self': {'id': 'p1'}, 'username': ''}), isNull);
    });
  });

  group('مفتاح هوية العميل في الاستيراد ودمج النسخ', () {
    test('دمج نسختين لا يدمج عملاء بلا مستخدم ولا يحوّل حركاتهم', () {
      final local = {
        'customers': [
          {'id': 'm1', 'name': 'أحمد'},
          {'id': 'm2', 'name': 'سعد'},
        ],
        'transactions': [
          {'id': 't1', 'opId': 'op1', 'customerId': 'm1', 'type': 'charge', 'amount': 1000, 'date': '2026-12-01'},
          {'id': 't2', 'opId': 'op2', 'customerId': 'm2', 'type': 'charge', 'amount': 2000, 'date': '2026-12-01'},
        ],
        'closedPeriods': [],
        'settings': <String, dynamic>{},
      };
      final remote = {
        'customers': [
          {'id': 'm3', 'name': 'كريم'},
          {'id': 'm1', 'name': 'أحمد'},
        ],
        'transactions': [
          {'id': 't3', 'opId': 'op3', 'customerId': 'm3', 'type': 'charge', 'amount': 3000, 'date': '2026-12-01'},
        ],
        'closedPeriods': [],
        'settings': <String, dynamic>{},
      };
      final merged = AppState.debugMergeState(local, remote);
      final ids = (merged['customers'] as List).map((c) => '${(c as Map)['id']}').toSet();
      expect(ids, {'m1', 'm2', 'm3'});
      final byOp = {
        for (final t in merged['transactions'] as List)
          '${(t as Map)['opId']}': '${t['customerId']}'
      };
      expect(byOp['op1'], 'm1');
      expect(byOp['op2'], 'm2');
      expect(byOp['op3'], 'm3');
    });

    test('استيراد عملاء بلا مستخدم لا يسقط إلا المكرر فعلاً', () async {
      final s = await _open([]);
      final added = await s.importLocalCustomers([
        {'id': 'i1', 'name': 'أ', 'phone': '0771'},
        {'id': 'i2', 'name': 'ب', 'phone': '0772'},
        {'id': 'i3', 'name': 'ج'},
        {'id': 'i4', 'name': 'أ', 'phone': '0771'},
      ]);
      expect(added, 3);
    });
  });
}

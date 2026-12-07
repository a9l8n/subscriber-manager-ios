// تطابق ربط مشترك البوابة بالعميل المحلي: الفهرس الجديد مقابل الخوارزمية القديمة (المسح الكامل)
// منسوخة من الكود قبل 49660ef مع تصحيح واحد مقصود فقط: null/فارغ/'null' ليست مفاتيح هوية
// (كان '${null}' يصير 'null' فيطابق عميلاً بلا اسم). قواعد الصحة المستقلة في customer_match_rules_test. يغطي: معرّفات مكررة، حالات غامضة، local:، مسافات وحالة أحرف،
// قيم فارغة/null، عناصر غير Map، واستبدال القائمة والحذف والإضافة والاستيراد عبر الدوال العامة.
@Tags(['integration'])
library;

import 'dart:convert';
import 'dart:math';

import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:intl/date_symbol_data_local.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';
import 'package:wakeel_app/services/app_state.dart';
import 'package:wakeel_app/services/ftth_api.dart';

// ───── الخوارزمية القديمة حرفياً ─────
Map<String, dynamic> _m(Object? v) =>
    v is Map ? Map<String, dynamic>.from(v) : <String, dynamic>{};
String _norm(Object? value) {
  if (value == null) return '';
  final k = '$value'.trim().toLowerCase();
  return k == 'null' ? '' : k;
}

String _ik(Object? value) {
  if (value == null) return '';
  final k = '$value'.trim();
  return k == 'null' ? '' : k;
}

String _user(Map<String, dynamic> c) =>
    _norm(c['username'] ?? c['user'] ?? c['profile']);
List<Map<String, dynamic>> _list(Object? value) => value is List
    ? value.whereType<Map>().map((i) => Map<String, dynamic>.from(i)).toList()
    : <Map<String, dynamic>>[];

Map<String, dynamic>? oldMatch(
    List<Map<String, dynamic>> customers, Map<String, dynamic> portal) {
  final id = _ik(_m(portal['self'])['id'] ?? portal['portalSubscriptionId']);
  if (id.startsWith('local:')) {
    final cid = _ik(id.substring(6));
    final hit = cid.isEmpty
        ? <Map<String, dynamic>>[]
        : customers.where((c) => _ik(c['id']) == cid).toList();
    if (hit.length == 1) return hit.first;
  }
  if (id.isNotEmpty) {
    final sameId = customers
        .where((c) => _ik(c['portalSubscriptionId']) == id)
        .toList();
    if (sameId.length == 1) return sameId.first;
    if (sameId.length > 1) return null;
  }
  final user = _norm(portal['username']);
  if (user.isNotEmpty) {
    final sameUser = customers.where((c) => _user(c) == user).toList();
    if (sameUser.length == 1) return sameUser.first;
    if (sameUser.length > 1) return null;
  }
  final portalName =
      _norm(_m(portal['customer'])['displayValue'] ?? portal['customerName']);
  if (portalName.isEmpty) return null;
  final sameName = customers
      .where((c) => _norm(c['name'] ?? c['firstname']) == portalName)
      .toList();
  if (sameName.isEmpty) return null;
  return sameName.length == 1 ? sameName.first : null;
}

// ───── بيانات عشوائية بمجمّعات صغيرة لتوليد التكرار والغموض ─────
const _ids = ['a', 'b', 'c', 'd', 'e', 'f', null, 'a'];
const _pids = ['p1', ' p1 ', 'p2', 'p3', 'p4', '', null, 'p5', 'p2'];
const _users = ['U1', 'u1', 'u2 ', 'u3', 'U4', '', null];
const _names = ['علي', ' علي', 'Sara', 'sara', 'حسن', '', null, 'زيد'];
T? _pick<T>(Random r, List<T?> xs) => xs[r.nextInt(xs.length)];

Object _cust(Random r, int i) {
  if (r.nextInt(25) == 0) return 'ليس خريطة';
  final c = <String, dynamic>{};
  final id = _pick(r, _ids);
  c['id'] = id == null ? null : '$id$i';
  if (r.nextInt(4) == 0) c['id'] = _pick(r, _ids); // معرّفات مكررة عمداً
  if (r.nextBool()) c['portalSubscriptionId'] = _pick(r, _pids);
  final k = r.nextInt(4);
  if (k == 0) {
    c['username'] = _pick(r, _users);
  } else if (k == 1) {
    c['user'] = _pick(r, _users);
  } else if (k == 2) {
    c['profile'] = _pick(r, _users);
  }
  if (r.nextBool()) {
    c['name'] = _pick(r, _names);
  } else {
    c['firstname'] = _pick(r, _names);
  }
  c['debt'] = r.nextInt(5) * 1000;
  return c;
}

List<Map<String, dynamic>> _probes() {
  final out = <Map<String, dynamic>>[];
  for (final id in [..._pids, 'local:a', 'local:b0', 'local:null', 'local:x', 'zz']) {
    for (final u in _users) {
      for (final n in _names) {
        out.add({
          if (id != null) 'self': {'id': id},
          'username': u,
          'customer': {'displayValue': n},
        });
      }
    }
  }
  out.add({'portalSubscriptionId': 'p1', 'username': null, 'customerName': 'علي'});
  out.add({'self': {}, 'customerName': 'Sara'});
  return out;
}

int _n = 0;
Future<AppState> _open() async {
  final name = 'match_${DateTime.now().microsecondsSinceEpoch}_${_n++}.db';
  final db = await openDatabase('${await getDatabasesPath()}/$name', version: 1);
  await db.execute(
      'CREATE TABLE IF NOT EXISTS app_state (id TEXT PRIMARY KEY, json TEXT NOT NULL, updated_at TEXT NOT NULL)');
  await db.insert('app_state', {
    'id': 'app',
    'json': jsonEncode({
      'customers': [],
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
  return s;
}

List<int> _compareAll(AppState s, String phase, {bool requireBoth = true}) {
  final cs = _list(s.localState['customers']);
  var hits = 0, nulls = 0;
  for (final p in _probes()) {
    final want = oldMatch(cs, p);
    final got = s.debugMatch(p);
    expect(got, equals(want), reason: '$phase: probe=$p');
    want == null ? nulls++ : hits++;
  }
  // الاختبار يكون بلا معنى إذا كل النتائج null أو كلها تطابق
  if (requireBoth) {
    expect(hits, greaterThan(0), reason: '$phase: لا توجد حالات تطابق');
    expect(nulls, greaterThan(0), reason: '$phase: لا توجد حالات غامضة/مفقودة');
  }
  return [hits, nulls];
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  setUpAll(() async {
    await initializeDateFormatting('en');
    sqfliteFfiInit();
    databaseFactory = databaseFactoryFfi;
  });

  test('بيانات عشوائية (40 مجموعة): الجديد = القديم لكل الاستعلامات', () async {
    final s = await _open();
    var hits = 0, nulls = 0;
    for (var seed = 0; seed < 40; seed++) {
      final r = Random(seed);
      final size = 3 + r.nextInt(14);
      s.localState['customers'] = [for (var i = 0; i < size; i++) _cust(r, i)];
      final c = _compareAll(s, 'seed=$seed', requireBoth: false);
      hits += c[0];
      nulls += c[1];
    }
    expect(hits, greaterThan(100));
    expect(nulls, greaterThan(100));
  });

  test('حالات محددة: تكرار المعرف غامض، local: مباشر، الاسم بعد فشل المستخدم', () async {
    final s = await _open();
    s.localState['customers'] = [
      {'id': 'x1', 'portalSubscriptionId': 'p1', 'name': 'علي', 'debt': 1000},
      {'id': 'x2', 'portalSubscriptionId': 'p1', 'name': 'حسن', 'debt': 2000},
      {'id': 'x3', 'username': 'u9', 'name': 'زيد', 'debt': 3000},
      {'id': 'x4', 'name': 'سارة', 'debt': 4000},
    ];
    // معرّف بوابة مكرر لعميلين = غامض = لا ربط (لا يذهب الدين لأحدهما)
    expect(s.debugMatch({'self': {'id': 'p1'}, 'username': 'u9'}), isNull);
    expect(s.debugMatch({'self': {'id': 'local:x4'}})!['id'], 'x4');
    expect(s.debugMatch({'self': {'id': 'p7'}, 'username': 'U9 '})!['id'], 'x3');
    expect(
        s.debugMatch({'self': {'id': 'p7'}, 'username': '', 'customer': {'displayValue': 'سارة'}})!['id'],
        'x4');
    _compareAll(s, 'fixed');
  });

  test('بعد الإضافة/الحذف/الاستيراد عبر الدوال العامة: الفهرس يتحدّث ولا يبقى ربط قديم', () async {
    final s = await _open();
    s.localState['customers'] = [
      {'id': 'k1', 'portalSubscriptionId': 'p1', 'username': 'u1', 'name': 'علي'},
      {'id': 'k2', 'portalSubscriptionId': 'p2', 'username': 'u2', 'name': 'حسن'},
    ];
    expect(s.debugMatch({'self': {'id': 'p2'}})!['id'], 'k2');

    // حذف: لا يبقى ربط بالعميل المحذوف
    await s.deleteSubscriberData('p2', username: 'u2');
    expect(s.debugMatch({'self': {'id': 'p2'}}), isNull);
    expect(s.debugMatch({'self': {'id': 'p9'}, 'username': 'u2'}), isNull);
    expect(s.debugMatch({'self': {'id': 'p1'}})!['id'], 'k1');

    // إضافة عميل جديد عبر حفظ الهاتف (يضيف عميلاً لاشتراك بلا عميل)
    await s.savePortalCustomerPhone(
        portalSubscriptionId: 'p3', username: 'u3', name: 'زيد', phone: '0770');
    expect(s.debugMatch({'self': {'id': 'p3'}})?['phone'], '0770');

    // استيراد يُنشئ تكراراً بالاسم: الربط بالاسم يصبح غامضاً
    await s.importLocalCustomers([
      {'id': 'k9', 'name': 'علي', 'username': 'u99'}
    ]);
    expect(
        s.debugMatch({'self': {'id': 'p8'}, 'username': '', 'customer': {'displayValue': 'علي'}}),
        equals(oldMatch(_list(s.localState['customers']),
            {'self': {'id': 'p8'}, 'username': '', 'customer': {'displayValue': 'علي'}})));

    // تحديث (استبدال القائمة بنفس الطول ونسخة معدّلة): يجب ألا يبقى المفتاح القديم
    final upd = _list(s.localState['customers']);
    upd.firstWhere((c) => c['id'] == 'k1')['portalSubscriptionId'] = 'p100';
    s.localState['customers'] = upd;
    expect(s.debugMatch({'self': {'id': 'p1'}, 'username': ''}), isNull);
    expect(s.debugMatch({'self': {'id': 'p100'}})!['id'], 'k1');
    _compareAll(s, 'after-mutations');
  });

  test('النتيجة نسخة: تعديلها لا يغيّر العميل المخزّن (مثل القديم)', () async {
    final s = await _open();
    s.localState['customers'] = [
      {'id': 'k1', 'portalSubscriptionId': 'p1', 'name': 'علي', 'debt': 5}
    ];
    final m = s.debugMatch({'self': {'id': 'p1'}})!;
    m['debt'] = 999;
    expect(_list(s.localState['customers']).first['debt'], 5);
  });
}

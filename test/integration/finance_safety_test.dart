// سلامة الأرصدة عند الدمج، منع التكرار مع اختلاف البيانات الوصفية، والاسترجاع بعد تلف/انقطاع.
@Tags(['integration'])
library;

import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';
import 'package:wakeel_app/services/app_state.dart';
import 'package:wakeel_app/services/finance/finance_time.dart';
import 'package:wakeel_app/services/ftth_api.dart';

int _n = 0;

FtthApi _api() =>
    FtthApi(client: MockClient((r) async => http.Response('{}', 404)));

Future<String> _seed(Map<String, dynamic> state) async {
  final name = 'fsafe_${DateTime.now().microsecondsSinceEpoch}_${_n++}.db';
  final path = '${await getDatabasesPath()}/$name';
  final db = await openDatabase(path, version: 1);
  await db.execute(
      'CREATE TABLE IF NOT EXISTS app_state (id TEXT PRIMARY KEY, json TEXT NOT NULL, updated_at TEXT NOT NULL)');
  await db.insert('app_state', {
    'id': 'app',
    'json': jsonEncode(state),
    'updated_at': DateTime.now().toUtc().toIso8601String(),
  });
  await db.close();
  return name;
}

Map<String, dynamic> _base() => {
      'customers': [
        {
          'id': 'c1',
          'name': 'أحمد',
          'username': 'ahmed',
          'portalSubscriptionId': 'S1',
          'openingDebt': 7000,
          'ledgerAdjust': 1000,
          'debt': 5000,
        }
      ],
      'transactions': [],
      'closedPeriods': [],
      'settings': <String, dynamic>{
        'ftthDebts': {'S2': 3000},
      },
    };

Future<AppState> _open(String db) async {
  final s = AppState.forTest(api: _api(), dbName: db);
  s.notifier = (id, t, b, {String payload = ''}) async {};
  await s.loadLocal();
  return s;
}

Map<String, dynamic> _cust(AppState s, String id) => (s.localState['customers']
        as List)
    .cast<Map>()
    .map((e) => Map<String, dynamic>.from(e))
    .firstWhere((c) => '${c['id']}' == id);

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  setUpAll(() {
    sqfliteFfiInit();
    databaseFactory = databaseFactoryFfi;
  });

  final month = FinRange.month();

  group('الدمج لا يصفّر ولا يغيّر الأرصدة', () {
    test('نسخة قادمة بأرصدة صفرية لنفس المشترك: رصيد الجهاز الحالي يبقى', () async {
      final s = await _open(await _seed(_base()));
      final before = _cust(s, 'c1');
      final debtBefore = s.debtForCustomer(before);
      final incoming = _base();
      final c = (incoming['customers'] as List).first as Map<String, dynamic>;
      c['openingDebt'] = 0;
      c['ledgerAdjust'] = 0;
      c['debt'] = 0;
      c['ledgerV'] = 99;
      await s.importBackup(incoming, merge: true);
      final after = _cust(s, 'c1');
      expect(after['openingDebt'], before['openingDebt']);
      expect(after['ledgerAdjust'], before['ledgerAdjust']);
      expect(after['debt'], before['debt']);
      expect(after['ledgerV'], before['ledgerV']);
      expect(s.debtForCustomer(after), debtBefore);
    });

    test('نسخة قادمة بلا حقول رصيد: لا تُمحى حقول الجهاز الحالي', () async {
      final s = await _open(await _seed(_base()));
      final before = _cust(s, 'c1'); // بعد ترحيل الدفتر عند التحميل
      final debtBefore = s.debtForCustomer(before);
      final incoming = _base();
      final c = (incoming['customers'] as List).first as Map<String, dynamic>;
      c
        ..remove('openingDebt')
        ..remove('ledgerAdjust')
        ..remove('debt');
      await s.importBackup(incoming, merge: true);
      final after = _cust(s, 'c1');
      for (final k in ['openingDebt', 'ledgerAdjust', 'ledgerV', 'debt']) {
        expect(after[k], before[k], reason: k);
      }
      expect(s.debtForCustomer(after), debtBefore);
    });

    test('قيمة رصيد مختلفة من جهاز آخر: لا تُطبَّق بصمت، وتُسجَّل للمراجعة', () async {
      final s = await _open(await _seed(_base()));
      final before = _cust(s, 'c1');
      final incoming = _base();
      ((incoming['customers'] as List).first as Map)['openingDebt'] = 1234;
      await s.importBackup(incoming, merge: true);
      expect(_cust(s, 'c1')['openingDebt'], before['openingDebt']);
      final cf = (s.settings['financeMergeConflicts'] as List? ?? [])
          .where((c) => (c as Map)['kind'] == 'balanceDiverged');
      expect(cf, isNotEmpty);
    });

    test('ديون بوابة منفردة بالقادم تُضاف؛ وديون الحالي لا تتبدل', () async {
      final s = await _open(await _seed(_base()));
      final incoming = _base();
      (incoming['settings'] as Map)['ftthDebts'] = {'S2': 0, 'S9': 4000};
      await s.importBackup(incoming, merge: true);
      expect(s.debtFor('S2'), 3000, reason: 'الحالي يغلب');
      expect(s.debtFor('S9'), 4000, reason: 'المنفرد بالقادم يُحفظ');
    });

    test('تكرار الدمج مرتين لا يغيّر أي رصيد ولا يضيف تعارضات رصيد', () async {
      final s = await _open(await _seed(_base()));
      final incoming = _base();
      await s.importBackup(incoming, merge: true);
      await s.importBackup(incoming, merge: true);
      final conflicts = (s.settings['financeMergeConflicts'] as List? ?? [])
          .where((c) => (c as Map)['kind'] == 'balanceChange');
      expect(conflicts, isEmpty);
      final eng = s.financeReport()['engine'] as Map;
      expect(s.totalDebt, (eng['debts'] as Map)['totalDebt']);
    });
  });

  group('منع التكرار مع اختلاف البيانات الوصفية', () {
    test('نفس opId ونفس المبلغ ووقت مختلف/وصف مختلف: تُحتسب مرة واحدة', () async {
      final s = await _open(await _seed(_base()));
      await s.addPayment('S1', 2000, username: 'ahmed', note: 'أصل');
      final tx = s.transactions.firstWhere((t) => t['type'] == 'income');
      final incoming = _base();
      incoming['transactions'] = [
        {
          ...tx,
          'description': 'وصف مختلف',
          'customerName': 'اسم آخر',
          'collectedBy': 'جهاز ثانٍ',
          'note': 'ملاحظة أخرى',
        }
      ];
      await s.importBackup(incoming, merge: true);
      expect(
          s.transactions.where((t) => t['opId'] == tx['opId']).length, 1,
          reason: 'معرّف واحد = عملية واحدة');
      expect(s.finance.summarize(month).payments, 2000);
    });

    test('نفس opId لكن مبلغ مختلف: لا حذف صامت، يُسجَّل تعارض', () async {
      final s = await _open(await _seed(_base()));
      await s.addPayment('S1', 2000, username: 'ahmed');
      final tx = s.transactions.firstWhere((t) => t['type'] == 'income');
      final incoming = _base();
      incoming['transactions'] = [
        {...tx, 'amount': 9999}
      ];
      await s.importBackup(incoming, merge: true);
      expect(s.transactions.where((t) => t['opId'] == tx['opId']).length, 1);
      expect(s.finance.summarize(month).payments, 2000, reason: 'الحالي يغلب');
      final cf = (s.settings['financeMergeConflicts'] as List? ?? []);
      expect(cf, isNotEmpty);
    });

    test('عمليتان متشابهتان (مبلغ/مشترك/وقت) بمعرّفين مختلفين: كلتاهما حقيقية', () async {
      final s = await _open(await _seed(_base()));
      await s.addPayment('S1', 2000, username: 'ahmed');
      await s.addPayment('S1', 2000, username: 'ahmed');
      expect(s.finance.summarize(month).payments, 4000);
    });
  });

  group('الاسترجاع والانقطاع', () {
    test('إعادة فتح التطبيق بعد العملية: مرة واحدة بالضبط', () async {
      final db = await _seed(_base());
      final s = await _open(db);
      await s.addPayment('S2', 1000);
      final again = await _open(db);
      expect(again.finance.summarize(month).payments, 1000);
      expect(again.debtFor('S2'), 2000);
      final third = await _open(db);
      expect(third.finance.summarize(month).payments, 1000);
    });

    test('تلف سجل الحالة (انقطاع أثناء الكتابة): يُسترجع آخر وضع سليم لا حالة فارغة', () async {
      final db = await _seed(_base());
      final s = await _open(db);
      await s.addPayment('S2', 1000);
      await s.addPayment('S2', 500);
      final path = '${await getDatabasesPath()}/$db';
      final raw = await openDatabase(path);
      await raw.update('app_state', {'json': '{"customers": [ {"id": "c1"'},
          where: 'id = ?', whereArgs: ['app']);
      await raw.close();
      final r = await _open(db);
      expect(r.recoveredFromPrev, isTrue);
      expect((r.localState['customers'] as List), isNotEmpty,
          reason: 'لم تُصفَّر قاعدة المشتركين');
      expect(_cust(r, 'c1')['openingDebt'], 7000);
      expect(r.finance.summarize(month).payments, 1000,
          reason: 'آخر نسخة سليمة قبل العملية الأخيرة، ولا تضخّم');
    });

    test('الصف السابق لا يُنشأ حالة تالفة: كل كتابة تحفظ السابق بنفس المعاملة', () async {
      final db = await _seed(_base());
      final s = await _open(db);
      await s.addPayment('S2', 1000);
      final raw = await openDatabase('${await getDatabasesPath()}/$db');
      final rows = await raw.query('app_state', columns: ['id', 'json']);
      await raw.close();
      final ids = rows.map((e) => e['id']).toSet();
      expect(ids.contains('app'), isTrue);
      expect(ids.contains('app_prev'), isTrue);
      for (final r in rows.where((e) => e['id'] == 'app' || e['id'] == 'app_prev')) {
        expect(() => jsonDecode('${r['json']}'), returnsNormally);
      }
    });

    test('الاسترجاع من نسخة مالية ثم المزامنة: المقبوض والأرصدة ثابتة', () async {
      final s = await _open(await _seed(_base()));
      await s.addPayment('S2', 1000);
      await s.addPayment('S1', 2000, username: 'ahmed');
      final backup = jsonEncode(s.buildFinanceBackup());
      final debtBefore = s.totalDebt;
      final collected = s.finance.summarize(month).collected;
      await s.restoreFinanceBackup(backup);
      await s.importBackup(jsonDecode(jsonEncode(s.exportBackup())) as Map<String, dynamic>,
          merge: true);
      expect(s.finance.summarize(month).collected, collected);
      expect(s.totalDebt, debtBefore);
    });
  });

  group('إقفال الحساب ينهي الدورة', () {
    test('ما قبل الإقفال بالمقفولة، وما بعده بالجديدة، بلا ضياع ولا تكرار', () async {
      final db = await _seed(_base());
      final s = await _open(db);
      await s.addPayment('S2', 1000);
      await Future<void>.delayed(const Duration(milliseconds: 20));
      await s.closeCycle(ownerDue: 0, ownerPaid: 0);
      await Future<void>.delayed(const Duration(milliseconds: 20));
      await s.addPayment('S2', 500);
      final e = s.finance;
      final all = FinRange.allCycles();
      expect(all.length, 2);
      expect(e.summarize(all.first).payments, 1000);
      expect(e.summarize(all.last).payments, 500);
      expect(s.closedPeriods.single['cycleFrom'], isNotNull);
      // إعادة فتح التطبيق: الحدود تُستعاد من الإقفال المحفوظ
      final again = await _open(db);
      again.finance;
      expect(FinRange.allCycles().length, 2);
      expect(again.finance.summarize(FinRange.allCycles().last).payments, 500);
    });
  });

  group('إقفال الحساب: سلامة وحماية', () {
    Future<AppState> opened() async {
      final s = await _open(await _seed(_base()));
      await s.addPayment('S2', 1000);
      await s.addPayment('S1', 2000, username: 'ahmed');
      await Future<void>.delayed(const Duration(milliseconds: 20));
      return s;
    }

    test('لا يغيّر الديون ولا يحذف عمليات ولا يمس الشهري', () async {
      final s = await opened();
      final debt = s.totalDebt;
      final txN = s.transactions.length;
      final histN = (s.settings['ftthHistory'] as List).length;
      final monthBefore = s.finance.summarize(month).collected;
      final c1 = Map<String, dynamic>.from(_cust(s, 'c1'));
      await s.closeCycle(ownerDue: 0, ownerPaid: 0);
      expect(s.totalDebt, debt);
      expect(s.debtFor('S2'), 2000);
      expect(s.transactions.length, txN);
      expect((s.settings['ftthHistory'] as List).length, histN);
      expect(_cust(s, 'c1')['openingDebt'], c1['openingDebt']);
      expect(_cust(s, 'c1')['debt'], c1['debt']);
      expect(s.finance.summarize(month).collected, monthBefore,
          reason: 'التقرير الشهري مستقل عن الدورة');
      final p = s.closedPeriods.single;
      expect(p['collected'], monthBefore);
      expect((p['uids'] as List).length, txN + histN);
      expect(p['netCashFlow'], isNotNull);
    });

    test('ضغطتان/استدعاءان متزامنان: إقفال واحد فقط', () async {
      final s = await opened();
      final r = await Future.wait([
        s.closeCycle(ownerDue: 0, ownerPaid: 0).then((_) => 'ok', onError: (_) => 'err'),
        s.closeCycle(ownerDue: 0, ownerPaid: 0).then((_) => 'ok', onError: (_) => 'err'),
      ]);
      expect(r.where((x) => x == 'ok').length, 1);
      expect(s.closedPeriods.length, 1);
    });

    test('إقفال ثانٍ فوراً بلا عمليات جديدة مرفوض', () async {
      final s = await opened();
      await s.closeCycle(ownerDue: 0, ownerPaid: 0);
      await Future<void>.delayed(const Duration(milliseconds: 20));
      expect(() => s.closeCycle(ownerDue: 0, ownerPaid: 0), throwsStateError);
      expect(s.closedPeriods.length, 1);
    });

    test('عمليات متزامنة مع الإقفال: كل عملية بدورة واحدة بالضبط', () async {
      final s = await opened();
      await Future.wait([
        for (var i = 1; i <= 10; i++) s.addPayment('S2', i * 10.0),
        s.closeCycle(ownerDue: 0, ownerPaid: 0),
        for (var i = 11; i <= 20; i++) s.addPayment('S2', i * 10.0),
      ]);
      final e = s.finance;
      final all = FinRange.allCycles();
      expect(all.length, 2);
      final a = e.summarize(all.first).payments;
      final b = e.summarize(all.last).payments;
      final expected = 1000 + 2000 + 10.0 * (20 * 21 / 2);
      expect(a + b, expected, reason: 'لا فقدان ولا احتساب مزدوج');
      final ids = [
        for (final c in all) ...e.query(range: c, kinds: finCollectedKinds).map((t) => t.uid)
      ];
      expect(ids.toSet().length, ids.length);
    });

    test('عملية قديمة تصل بالمزامنة بعد الإقفال: تُعلَّم للمراجعة والدورة المقفولة لا تتغير', () async {
      final s = await opened();
      await s.closeCycle(ownerDue: 0, ownerPaid: 0);
      final p0 = Map<String, dynamic>.from(s.closedPeriods.single);
      final collected0 = p0['collected'];
      final incoming = _base();
      incoming['transactions'] = [
        {
          'id': 'late1',
          'opId': 'op_late_1',
          'type': 'income',
          'amount': 35000,
          'createdAt': DateTime.now()
              .toUtc()
              .subtract(const Duration(days: 1))
              .toIso8601String(),
          'customerId': 'c1',
          'customerName': 'أحمد',
        }
      ];
      await s.importBackup(incoming, merge: true);
      final p1 = s.closedPeriods.single;
      expect(p1['collected'], collected0, reason: 'لقطة الإقفال لا تتغير بصمت');
      expect((p1['uids'] as List).contains('op_late_1'), isFalse);
      final late = s.lateArrivals(p1);
      expect(late.map((t) => t.uid), contains('op_late_1'));
      expect(late.length, 1);
      expect(s.closedUids(p1['cycleFrom'] as String)!.contains('op_late_1'), isFalse);
      // لا تظهر بالدورة المفتوحة الجديدة
      expect(
          s.finance.query(range: FinRange.cycle(), kinds: finCollectedKinds)
              .any((t) => t.uid == 'op_late_1'),
          isFalse);
    });
  });

  group('الرصيد الدائن كما هو', () {
    test('تسديد أكبر من دين البوابة: لا يصير الرصيد سالباً (السلوك الحالي)', () async {
      final s = await _open(await _seed(_base()));
      await s.addPayment('S2', 5000);
      expect(s.debtFor('S2'), greaterThanOrEqualTo(0));
      expect(s.totalDebt, greaterThanOrEqualTo(0));
      expect(s.finance.summarize(month).payments, 5000,
          reason: 'المقبوض الفعلي يُحتسب كاملاً');
    });
  });
}

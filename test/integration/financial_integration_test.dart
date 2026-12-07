// اختبارات تكامل: AppState + قاعدة SQLite حقيقية (sqflite_common_ffi) + عمليات مالية + مزامنة.
// تُشغَّل بمرحلة منفصلة بالـ Quality Gate (تضيف sqflite_common_ffi مؤقتاً في CI فقط).
//   flutter pub add --dev sqflite_common_ffi sqlite3_flutter_libs && flutter test --tags integration test/integration
@Tags(['integration'])
library;

import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';
import 'package:wakeel_app/screens/home_screen.dart';
import 'package:wakeel_app/services/app_state.dart';
import 'package:wakeel_app/services/debt_intents.dart';
import 'package:wakeel_app/services/ftth_api.dart';
import 'package:wakeel_app/services/reconciliation.dart';

int _n = 0;

FtthApi _api() =>
    FtthApi(client: MockClient((r) async => http.Response('{}', 404)));

Future<String> _seed(Map<String, dynamic> state) async {
  final name = 'it_${DateTime.now().microsecondsSinceEpoch}_${_n++}.db';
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

Map<String, dynamic> _legacy() => {
      'customers': [
        {
          'id': 'c1',
          'name': 'أحمد',
          'username': 'ahmed',
          'portalSubscriptionId': 'S1',
          'openingDebt': 0,
          'debt': 5000,
        }
      ],
      'transactions': [],
      'closedPeriods': [],
      'settings': <String, dynamic>{
        'ftthDebts': {'S2': 3000},
      },
    };

Future<AppState> _open(String db, {List<String>? notes}) async {
  final s = AppState.forTest(api: _api(), dbName: db);
  s.notifier = (id, t, b, {String payload = ''}) async {
    notes?.add('$t|$b');
  };
  await s.loadLocal();
  return s;
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  setUpAll(() {
    sqfliteFfiInit();
    databaseFactory = databaseFactoryFfi;
  });

  group('الترحيل', () {
    test('يثبّت الرصيد القديم دون تغيير ويسجّل تقريراً قبل/بعد', () async {
      final db = await _seed(_legacy());
      final s = await _open(db);
      final c = s.customers.first;
      expect(s.debtForCustomer(c), 5000);
      expect(s.debtFor('S2'), 3000);
      final rows = s.reconciliationRows.where((r) => r.kind == 'customer');
      expect(rows.length, 1);
      expect(rows.first.before, 5000);
      expect(rows.first.after, 5000);
      expect(rows.first.changed, isFalse);
      expect(reconciliationCsv(s.reconciliationRows), contains('أحمد'));
    });

    test('قابل للتكرار: إعادة الفتح لا تغيّر الأرصدة ولا تضيف صفوفاً', () async {
      final db = await _seed(_legacy());
      final a = await _open(db);
      final d1 = a.debtForCustomer(a.customers.first);
      final p1 = a.debtFor('S2');
      final rows1 = a.reconciliationRows.length;
      final runs1 = a.migrationRuns.length;
      for (var i = 0; i < 3; i++) {
        final b = await _open(db);
        expect(b.debtForCustomer(b.customers.first), d1);
        expect(b.debtFor('S2'), p1);
        expect(b.reconciliationRows.length, rows1);
        expect(b.migrationRuns.length, runs1);
      }
    });

    test('نسخة ما قبل الترحيل موجودة، ثابتة، ولا تحوي بيانات بطاقات', () async {
      final db = await _seed(_legacy());
      final a = await _open(db);
      final j1 = await a.preMigrationBackupJson();
      expect(j1, isNotNull);
      final m = jsonDecode(j1!) as Map<String, dynamic>;
      expect((m['customers'] as List).first['debt'], 5000);
      final low = j1.toLowerCase();
      for (final k in ['cvv', 'cvc', 'cardnumber', 'card_number', 'pan', 'expiry']) {
        expect(low.contains('"$k"'), isFalse, reason: k);
      }
      await a.addDebtOp('S1', 700, note: 'x', opId: 'op-x');
      final b = await _open(db);
      expect(await b.preMigrationBackupJson(), j1,
          reason: 'لا تُستبدل بعد أول ترحيل');
      final exp = jsonEncode(b.exportFinancialBackup()).toLowerCase();
      expect(exp.contains('cvv'), isFalse);
    });
  });

  group('العمليات المالية', () {
    test('نفس opId لا يُسجَّل مرتين حتى بعد إعادة فتح التطبيق', () async {
      final db = await _seed(_legacy());
      final a = await _open(db);
      final r1 = await a.addDebtOp('S1', 1000, username: 'ahmed', note: 'n', opId: 'op-1');
      expect(r1.applied, isTrue);
      expect(a.debtFor('S1', username: 'ahmed'), 6000);
      final b = await _open(db);
      final r2 = await b.addDebtOp('S1', 1000, username: 'ahmed', note: 'n', opId: 'op-1');
      expect(r2.applied, isFalse);
      expect(b.debtFor('S1', username: 'ahmed'), 6000);
    });

    test('تفعيل مدفوع: الدين يبقى كما كان', () async {
      final db = await _seed(_legacy());
      final s = await _open(db);
      await s.recordActivationCharge('S2', 2500,
          chargeNote: 'c', payNote: 'p', paid: true, opId: 'act-1');
      expect(s.debtFor('S2'), 3000);
      await s.recordActivationCharge('S2', 2500,
          chargeNote: 'c', payNote: 'p', paid: true, opId: 'act-1');
      expect(s.debtFor('S2'), 3000);
    });

    test('فشل SQLite لا يحفظ نصف تفعيل مدفوع وإعادة المحاولة لا تكرر القيد', () async {
      final name = await _seed(_legacy());
      final s = await _open(name);
      final raw = await openDatabase('${await getDatabasesPath()}/$name');
      await raw.execute("""
        CREATE TRIGGER reject_activation_save BEFORE INSERT ON app_state
        WHEN NEW.id = 'app'
        BEGIN SELECT RAISE(ABORT, 'fixture failure'); END
      """);
      Future<void> record() => s.recordActivationCharge('S2', 2500,
          chargeNote: 'c', payNote: 'p', paid: true, opId: 'atomic-fixture');
      await expectLater(record(), throwsException);
      final stored = await raw.query('app_state', where: 'id = ?', whereArgs: ['app']);
      expect(stored.single['json'], isNot(contains('atomic-fixture')));
      await raw.execute('DROP TRIGGER reject_activation_save');

      await Future.wait([record(), record()]);
      final reopened = await _open(name);
      expect(reopened.debtFor('S2'), 3000);
      expect(reopened.portalHistory('S2').where((t) =>
          '${t['opId']}'.startsWith('atomic-fixture|')).map((t) => t['type']),
          ['charge', 'income']);
    });

    test('تفعيل غير مدفوع بدين سابق: يُضاف مرة واحدة', () async {
      final db = await _seed(_legacy());
      final s = await _open(db);
      await s.recordActivationCharge('S2', 2000,
          chargeNote: 'c', paid: false, opId: 'act-2');
      await s.recordActivationCharge('S2', 2000,
          chargeNote: 'c', paid: false, opId: 'act-2');
      expect(s.debtFor('S2'), 5000);
    });

    test('سياسة الدمج: customer تتجاهل رصيد البوابة المكرر', () async {
      final st = _legacy();
      (st['settings'] as Map)['ftthDebts'] = {'S1': 5000};
      final db = await _seed(st);
      final s = await _open(db);
      expect(s.debtOverlaps.map((e) => e.id), contains('S1'));
      final before = s.debtFor('S1', username: 'ahmed');
      await s.setMergePolicy('S1', 'customer');
      expect(s.debtOverlaps.where((e) => e.id == 'S1'), isEmpty);
      expect(s.debtFor('S1', username: 'ahmed'), lessThan(before));
      final b = await _open(db);
      expect(b.debtOverlaps.where((e) => e.id == 'S1'), isEmpty);
    });
  });

  group('نوايا التفعيل', () {
    Future<AppState> withIntent(String db,
        {DateTime? endBefore, List<String>? notes}) async {
      final s = await _open(db, notes: notes);
      s.subs = [
        {
          'self': {'id': 'S2'},
          'username': 'u2',
          'expires': '2026-12-05T00:00:00Z',
        }
      ];
      await s.beginDebtIntent(
        opId: 'int-1',
        id: 'S2',
        amount: 2000,
        chargeNote: 'تفعيل',
        paid: false,
        username: 'u2',
        name: 'مشترك',
        endBefore: endBefore ?? DateTime.utc(2026, 12, 5),
      );
      return s;
    }

    test('عملية معلّقة تمنع طلب تفعيل ثانٍ بعد إعادة الفتح', () async {
      final db = await _seed(_legacy());
      await withIntent(db);
      final reopened = await _open(db);
      await expectLater(
        reopened.beginDebtIntent(opId: 'int-2', id: 'S2',
            amount: 2000, chargeNote: 'تفعيل', paid: false),
        throwsStateError,
      );
      expect(reopened.financialIntents.single['opId'], 'int-1');
    });

    test('بلا تقدّم ولا دليل: تبقى معلّقة ولا يتغيّر الدين', () async {
      final s = await withIntent(await _seed(_legacy()));
      expect(await s.resolveDebtIntents(), 0);
      expect(s.debtFor('S2'), 3000);
      expect(s.pendingDebtIntentCount, 1);
      expect(s.reviewIntentCount, 0);
    });

    test('تقدّم تاريخ الانتهاء وحده: مراجعة يدوية، لا دين تلقائي، إشعار', () async {
      final notes = <String>[];
      final s = await withIntent(await _seed(_legacy()), notes: notes);
      s.subs = [
        {'self': {'id': 'S2'}, 'username': 'u2', 'expires': '2027-01-05T00:00:00Z'}
      ];
      expect(await s.resolveDebtIntents(), 0);
      expect(s.debtFor('S2'), 3000);
      expect(s.reviewIntentCount, 1);
      expect(notes.any((n) => n.contains('مراجعة')), isTrue);
    });

    test('تأكيد يدوي يسجّل الدين مرة واحدة فقط', () async {
      final db = await _seed(_legacy());
      final s = await withIntent(db);
      s.subs = [
        {'self': {'id': 'S2'}, 'username': 'u2', 'expires': '2027-01-05T00:00:00Z'}
      ];
      await s.resolveDebtIntents();
      await s.confirmIntentRecord('int-1');
      await s.confirmIntentRecord('int-1');
      expect(s.debtFor('S2'), 5000);
      final b = await _open(db);
      expect(b.debtFor('S2'), 5000);
      expect(b.financialIntents.first['status'], IntentStatus.recovered);
    });

    test('دليل رسمي مؤكد: استرجاع تلقائي مرة واحدة + إشعار', () async {
      final notes = <String>[];
      final s = await withIntent(await _seed(_legacy()), notes: notes);
      s.activationProof = (_) async => Proof.confirmed;
      expect(await s.resolveDebtIntents(), 1);
      expect(await s.resolveDebtIntents(), 0);
      expect(s.debtFor('S2'), 5000);
      expect(notes.any((n) => n.contains('استُرجع')), isTrue);
    });

    test('بعد 48 ساعة: لا حذف، تتحول لمراجعة وتبقى بعد إعادة الفتح', () async {
      final st = _legacy();
      (st['settings'] as Map)['debtIntents'] = {
        'old': {
          'id': 'S2',
          'amount': 100,
          'chargeNote': 'x',
          'paid': false,
          'username': 'u2',
          'name': 'قديم',
          'endBefore': '2026-12-05T00:00:00.000Z',
          'at': DateTime.now()
              .toUtc()
              .subtract(const Duration(hours: 60))
              .toIso8601String(),
          'status': 'pending',
        }
      };
      final db = await _seed(st);
      final s = await _open(db);
      s.subs = [
        {'self': {'id': 'S2'}, 'username': 'u2', 'expires': '2026-12-05T00:00:00Z'}
      ];
      await s.resolveDebtIntents();
      expect(s.reviewIntentCount, 1);
      expect(s.debtFor('S2'), 3000);
      final b = await _open(db);
      expect(b.reviewIntentCount, 1);
      expect(b.financialIntents.first['reason'], intentReasonTimeout);
    });

    test('تفعيل خارجي لنفس الاشتراك يغلق النية (لا دين مزدوج)', () async {
      final s = await withIntent(await _seed(_legacy()));
      await s.resolveExternal('S2');
      expect(s.pendingDebtIntentCount, 0);
      expect(s.financialIntents.first['status'], IntentStatus.dismissed);
      expect(s.debtFor('S2'), 3000);
    });
  });

  group('واصل لعميل محلي بلا اشتراك بوابة', () {
    test('معرّف local:<id> يُسجَّل على العميل نفسه وينقص دينه (لا مخزن وهمي)', () async {
      final st = _legacy();
      (st['customers'] as List).add({
        'id': 'c2',
        'name': 'محلي بلا بوابة',
        'openingDebt': 0,
        'debt': 8000,
      });
      final db = await _seed(st);
      final s = await _open(db);
      final c2 = s.customers.firstWhere((c) => c['id'] == 'c2');
      expect(s.debtForCustomer(c2), 8000);
      await s.addPayment('local:c2', 8000, username: 'null', note: 'تسديد');
      final b = await _open(db);
      final c2b = b.customers.firstWhere((c) => c['id'] == 'c2');
      expect(b.debtForCustomer(c2b), 0);
      final hist = b.settings['ftthHistory'];
      expect(hist is List && hist.any((h) => '${h['subId']}' == 'local:c2'), isFalse);
    });
  });

  group('حذف حركة', () {
    test('حذف تسديد يرجع الدين ويبقى بعد إعادة الفتح، ويُؤرشف', () async {
      final db = await _seed(_legacy());
      final s = await _open(db);
      expect(s.debtFor('S1', username: 'ahmed'), 5000);
      await s.addPayment('S1', 2000, username: 'ahmed', note: 'x');
      expect(s.debtFor('S1', username: 'ahmed'), 3000);
      final id = '${s.transactions.last['id']}';
      expect(await s.deleteOperation(portal: false, id: id), 1);
      expect(s.debtFor('S1', username: 'ahmed'), 5000);
      final b = await _open(db);
      expect(b.debtFor('S1', username: 'ahmed'), 5000);
      expect(b.transactions.any((t) => '${t['id']}' == id), isFalse);
      expect((b.settings['deletedOps'] as List).length, 1);
      expect(await b.deleteOperation(portal: false, id: id), 0);
      expect(await b.deleteOperation(portal: false, id: ''), 0);
    });

    test('حذف إضافة دين لمشترك بوابة يعيد الرصيد', () async {
      final db = await _seed(_legacy());
      final s = await _open(db);
      expect(s.debtFor('S2'), 3000);
      await s.addDebtOp('S2', 500, note: 'n', opId: 'op-del');
      expect(s.debtFor('S2'), 3500);
      final h = (s.settings['ftthHistory'] as List).last as Map;
      expect(await s.deleteOperation(portal: true, id: '${h['id']}'), 1);
      expect(s.debtFor('S2'), 3000);
    });
  });

  group('تفضيلات الرئيسية', () {
    test('ترتيب الأقسام وإخفاؤها يبقيان بعد إغلاق التطبيق وإعادة فتحه', () async {
      final db = await _seed(_legacy());
      final s = await _open(db);
      await s.setSetting('homeLayout', <String, dynamic>{
        'order': ['activity', 'finance', 'tasks', 'actions', 'stats', 'collection', 'chart'],
        'hidden': ['chart', 'collection'],
      });
      final b = await _open(db);
      final lay = normalizeHomeLayout(b.settings['homeLayout']);
      expect(lay.order.first, 'activity');
      expect(lay.order, hasLength(homeSectionKeys.length));
      expect(lay.hidden, {'chart', 'collection'});
    });
  });
}

// تكامل المحاسبة الموحّدة: AppState حقيقي + SQLite. عمليات فعلية → المحرك → تطابق مع سجل العمليات.
@Tags(['integration'])
library;

import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:flutter/material.dart';
import 'package:wakeel_app/screens/owner_ledger_screen.dart';
import 'package:http/http.dart' as http;
import 'package:intl/date_symbol_data_local.dart';
import 'package:http/testing.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';
import 'package:wakeel_app/services/app_state.dart';
import 'package:wakeel_app/services/cloud_backup_envelope.dart';
import 'package:wakeel_app/services/finance/finance_engine.dart';
import 'package:wakeel_app/services/finance/smart_workflow.dart';
import 'package:wakeel_app/services/finance/finance_time.dart';
import 'package:wakeel_app/services/finance/owner_reconciliation.dart';
import 'package:wakeel_app/services/ftth_api.dart';

int _n = 0;

FtthApi _api() =>
    FtthApi(client: MockClient((r) async => http.Response('{}', 404)));

Future<String> _seed(Map<String, dynamic> state) async {
  final name = 'fin_${DateTime.now().microsecondsSinceEpoch}_${_n++}.db';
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

Future<AppState> _open(String db) async {
  final s = AppState.forTest(api: _api(), dbName: db);
  s.notifier = (id, t, b, {String payload = ''}) async {};
  await s.loadLocal();
  return s;
}

double _sum(Iterable<FinTx> l) => l.fold<double>(0, (a, t) => a + t.amount);

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  setUpAll(() async {
    await initializeDateFormatting('ar');
    sqfliteFfiInit();
    databaseFactory = databaseFactoryFfi;
  });

  test('الحركة الجديدة تحفظ مرة واحدة وتبقي أرصدة النسخة القديمة', () async {
    final db = await _seed(_base());
    final state = await _open(db);
    final debt = state.debtFor('S2');
    await state.saveOwnerOpening(DateTime(2025), {
      BoxAccount.cash: 50000, BoxAccount.electronic: 0, BoxAccount.portal: 0,
    });
    await state.saveOwnerMatch('observed', {BoxAccount.cash: 50000});
    Future<void> purchase() => state.saveSmartWork(
        id: 'topup-v2', kind: WorkKind.personalTopUp, amount: 30000,
        month: '2026-12');
    await Future.wait([purchase(), purchase()]);
    final reopened = await _open(db);
    expect(reopened.transactions.where((row) => row['id'] == 'topup-v2'), hasLength(1));
    expect(reopened.debtFor('S2'), debt);
    expect(reopened.smartWorkflow.personalRecoverable, 30000);
    expect(reopened.ownerExpectedBalances[BoxAccount.cash], 50000);
    expect(reopened.ownerExpectedBalances[BoxAccount.portal], 30000);
    expect(readBoxAmounts(reopened.ownerMatches.single['actual'])[BoxAccount.cash], 50000);
    expect(reopened.finance.summarize(FinRange.all).netCashFlow, 0);
    await reopened.saveSmartWork(
      id: 'salary-note', kind: WorkKind.personalFunding, amount: 100,
      month: '2026-12', account: 'cash', note: 'دفعة شخصية من راتب سابق',
    );
    final again = await _open(db);
    expect(again.transactions.singleWhere((r) => r['id'] == 'salary-note')['type'],
        'smart_finance');
    expect(again.finance.summarize(FinRange.all).expenses, 0);
    expect(again.finance.summarize(FinRange.all).netCashFlow, 100);

  });

  test('نسخة مشفرة تحافظ على شراء النواعم وقبضها دون مضاعفة عند الدمج',
      () async {
    final source = await _open(await _seed(_base()));
    await source.saveSmartWork(
      id: 'router-purchase-backup', kind: WorkKind.itemBuy, amount: 30000,
      month: '2026-12', account: 'cash', item: 'راوتر تجريبي', salePrice: 40000,
    );
    await source.saveSmartWork(
      id: 'router-receipt-backup', kind: WorkKind.itemReceipt, amount: 35000,
      month: '2026-12', account: 'electronic', ref: 'router-purchase-backup',
    );
    const phrase = 'synthetic finance test phrase';
    final envelope = await CloudBackupEnvelope.seal(
      jsonEncode(source.exportBackup()), phrase,
      version: "4.2.11+515", now: DateTime.utc(2026, 12, 5),
    );
    final payload = jsonDecode(await CloudBackupEnvelope.open(envelope, phrase))
        as Map<String, dynamic>;
    final targetDb = await _seed(_base());
    final target = await _open(targetDb);
    await target.importBackup(payload, merge: true);
    await target.importBackup(payload, merge: true);
    final restored = await _open(targetDb);
    expect(restored.smartWorkflow.itemDebt, 5000);
    expect(restored.smartWorkflow.profitReceived, 5000);
    expect(restored.debtFor('S2'), source.debtFor('S2'));
    expect(restored.transactions.where((r) => r['workKind'] != null), hasLength(2));
  });

  test('تصنيف الصرفية يتذكر آخر حركة محفوظة بعد إعادة فتح قاعدة 4.2.11', () async {
    final db = await _seed(_base());
    final app = await _open(db);
    await app.addPayment('S2', 1000);
    final priorDebt = app.totalDebt;
    await app.addOwnerEntry(kind: 'capitalIn', amount: 62000, date: '2025-04-01');
    await Future<void>.delayed(const Duration(milliseconds: 20));
    await app.closeCycle(ownerDue: 0, ownerPaid: 0);
    final archiveBefore = jsonEncode(app.closedPeriods);
    await app.saveSmartWork(id: 'expense-before-reopen', kind: WorkKind.expense,
        amount: 2000, month: '2026-12', account: 'cash',
        expenseCategory: WorkExpenseCategory.generator);
    final reopened = await _open(db);
    expect(reopened.lastSmartExpenseCategory, WorkExpenseCategory.generator);
    await reopened.saveSmartWork(id: 'expense-after-reopen', kind: WorkKind.expense,
        amount: 2000, month: '2026-12', account: 'cash',
        expenseCategory: WorkExpenseCategory.transport);
    final finalState = await _open(db);
    expect(finalState.lastSmartExpenseCategory, WorkExpenseCategory.transport);
    expect(finalState.finance.summarize(FinRange.all).expenses, 4000);
    expect(finalState.ownerSummary.capitalOutstanding, 62000);
    expect(finalState.totalDebt, priorDebt);
    expect(jsonEncode(finalState.closedPeriods), archiveBefore);
  });

  test('مطابقة صفرية تبقى بعد إعادة الفتح بلا حركة مالية أو تكرار', () async {
    final db = await _seed(_base());
    final state = await _open(db);
    expect(state.ownerExpectedBalances, isEmpty);
    await state.addOwnerEntry(kind: 'capitalIn', amount: 15, date: '2020-01-01');
    await state.addOwnerEntry(kind: 'capitalIn', amount: 20, date: '2020-02-01',
        opId: 'confirmed-capital');
    await state.addOwnerEntry(kind: 'capitalIn', amount: 20, date: '2020-02-01',
        opId: 'confirmed-capital');
    await state.saveOwnerOpening(DateTime(2020, 2), {BoxAccount.cash: 0});
    expect(state.ownerExpectedBalances[BoxAccount.cash], 20);
    final debt = state.debtFor('S2');
    await Future.wait([
      state.saveOwnerMatch('same-match', {BoxAccount.cash: 0}),
      state.saveOwnerMatch('same-match', {BoxAccount.cash: 0}),
    ]);
    final reopened = await _open(db);
    expect(reopened.ownerMatches, hasLength(1));
    expect(readBoxAmounts(reopened.ownerMatches.single['actual']), {BoxAccount.cash: 0});
    expect(reopened.transactions, isEmpty);
    expect(reopened.debtFor('S2'), debt);
    expect(reopened.ownerEntries, hasLength(2));
    expect(parseReconciliationAmount('٧٣٦٬٠٠٠'), 736000);
    expect(parseReconciliationAmount('Infinity'), isNull);
  });

  test('فشل حفظ المطابقة يترك السجل كما كان وإعادة المحاولة تضيف صفاً واحداً', () async {
    final db = await _seed(_base());
    final state = await _open(db);
    final raw = await openDatabase('${await getDatabasesPath()}/$db');
    await raw.execute("CREATE TRIGGER reject_match BEFORE INSERT ON app_state "
        "WHEN NEW.id = 'app' BEGIN SELECT RAISE(ABORT, 'fixture'); END");
    await expectLater(state.saveOwnerMatch('retry', {BoxAccount.master: 140000}),
        throwsException);
    expect(state.ownerMatches, isEmpty);
    await raw.execute('DROP TRIGGER reject_match');
    await state.saveOwnerMatch('retry', {BoxAccount.master: 140000});
    final restored = await _open(await _seed(_base()));
    await restored.restoreFinanceBackup(jsonEncode(state.buildFinanceBackup()));
    expect(readBoxAmounts(restored.ownerMatches.single['actual'])[BoxAccount.master], 140000);
  });

  test('لقطة المطابقة ثابتة بعد تغير مستحقات المالك', () async {
    final s = await _open(await _seed(_base()));
    await s.saveOwnerMatch('snapshot', {BoxAccount.cash: 123});
    final captured = readFinanceSnapshot(s.ownerMatches.single['snapshot'])!;
    expect(captured['debt'], s.totalDebt);
    expect(captured['ownerDue'], 0);
    await s.addOwnerEntry(kind: 'capitalIn', amount: 1200, date: '2026-01-01');
    expect(s.ownerComparisonInputs?['ownerDue'], 1200);
    expect(readFinanceSnapshot(s.ownerMatches.single['snapshot']), captured);
  });

  test('تصفير انتقائي وذرية النسخة واستعادة النطاق دون مس الديون', () async {
    final db = await _seed(_base());
    final s = await _open(db);
    final debt = s.totalDebt;
    await s.saveOwnerMatch('prior', {BoxAccount.cash: 380, BoxAccount.electronic: 20});
    final revision = s.financeResetRevision;
    final raw = await openDatabase('${await getDatabasesPath()}/$db');
    final before = await raw.query('app_backup_history');
    await raw.execute("CREATE TRIGGER reject_reset BEFORE INSERT ON app_state "
        "WHEN NEW.id = 'app' BEGIN SELECT RAISE(ABORT, 'fixture'); END");
    await expectLater(
        s.resetOwnerFinance('one', revision: revision, zero: {BoxAccount.cash}),
        throwsException);
    expect(s.financeResetHistory, isEmpty);
    expect(s.ownerMatches.first['id'], 'prior');
    expect(await raw.query('app_backup_history'), before);
    await raw.execute('DROP TRIGGER reject_reset');
    await Future.wait([
      s.resetOwnerFinance('one', revision: revision, zero: {BoxAccount.cash}),
      s.resetOwnerFinance('one', revision: revision, zero: {BoxAccount.cash}),
    ]);
    expect(s.financeResetHistory, hasLength(1));
    expect(readBoxAmounts(s.ownerMatches.first['actual']),
        {BoxAccount.cash: 0, BoxAccount.electronic: 20});
    expect(s.ownerMatches.first['snapshot'], isNull);
    expect(s.totalDebt, debt);
    await s.restoreLastOwnerReset('one', 'undo');
    final reopened = await _open(db);
    expect(readBoxAmounts(reopened.ownerMatches.first['actual']),
        {BoxAccount.cash: 380, BoxAccount.electronic: 20});
    expect(reopened.totalDebt, debt);
    expect(reopened.transactions, isEmpty);
  });

  test('الضبط الشامل يؤرشف النطاق ويحافظ على حركة لاحقة بعد التراجع', () async {
    final s = await _open(await _seed(_base()));
    await s.addOwnerEntry(kind: 'capitalIn', amount: 700, date: '2026-01-01');
    await s.saveOwnerOpening(DateTime(2026, 1, 1), {BoxAccount.cash: 10});
    await s.saveOwnerMatch('before', {BoxAccount.cash: 700, BoxAccount.portal: 60});
    await s.resetOwnerFinance('all', revision: s.financeResetRevision,
        zero: visibleBoxAccounts.toSet(), clearOpening: true, closeOwnerCycle: true);
    expect(s.ownerSummary.totalDue, 0);
    expect(s.ownerExpectedBalances, isEmpty);
    expect(s.ownerEntries, hasLength(1));
    await s.setDebt('S2', 4100, opId: 'later-change');
    final movements = jsonEncode(s.transactions);
    await s.restoreLastOwnerReset('all', 'revert-all');
    expect(s.ownerSummary.totalDue, 700);
    expect(s.debtFor('S2'), 4100);
    expect(jsonEncode(s.transactions), movements);
  });

  test('ترحيل رأس المال والأرصدة دون إنشاء حركة أو حذف الأرشيف', () async {
    final s = await _open(await _seed(_base()));
    final debt = s.totalDebt;
    await s.addOwnerEntry(kind: 'capitalIn', amount: 700, date: '2026-01-01');
    await s.addOwnerEntry(kind: 'rebateShare', amount: 100,
        date: '2026-01-02', note: 'synthetic');
    await s.saveOwnerMatch('measured', {BoxAccount.cash: 700});
    await s.resetOwnerFinance('cycle', revision: s.financeResetRevision,
        closeOwnerCycle: true, carryCapital: true, carryOpenings: {BoxAccount.cash});
    expect(s.ownerSummary.totalDue, 700);
    expect(s.ownerExpectedBalances[BoxAccount.cash], 700);
    expect(s.ownerEntries, hasLength(2));
    expect(s.financeResetHistory.single['archivedOwner']['totalDue'], 800);
    expect(s.totalDebt, debt);
    expect(s.transactions, isEmpty);
  });

  testWidgets('المالية تعود 30 مرة بعد التمرير والتوسيع وتبديل الثيم', (tester) async {
    final bucket = PageStorageBucket();
    final theme = ValueNotifier(ThemeMode.light);
    addTearDown(theme.dispose);
    final state = await tester.runAsync(() async => _open(await _seed(_base())));
    final vertical = find.byWidgetPredicate(
      (widget) => widget is Scrollable && widget.axisDirection == AxisDirection.down,
    );
    const sections = [
      'owner-matching-expansion',
      'owner-entries-expansion',
      'owner-credits-expansion',
    ];
    Future<void> display() => tester.pumpWidget(ValueListenableBuilder(
          valueListenable: theme,
          builder: (context, mode, _) => MaterialApp(
            theme: ThemeData.light(), darkTheme: ThemeData.dark(), themeMode: mode,
            home: Scaffold(body: Builder(builder: (context) => TextButton(
              onPressed: () => Navigator.of(context).push(MaterialPageRoute<void>(
                builder: (_) => PageStorage(bucket: bucket,
                    child: OwnerLedgerScreen(state: state)),
              )),
              child: const Text('فتح المالية'),
            ))),
          ),
        ));
    await display();
    for (var i = 0; i < 30; i++) {
      await tester.tap(find.text('فتح المالية'));
      await tester.pumpAndSettle();
      expect(find.byKey(const PageStorageKey('owner-finance-scroll-v2')), findsOneWidget);
      tester.state<ScrollableState>(vertical).position.jumpTo(0);
      await tester.pumpAndSettle();
      for (final key in sections) {
        final tile = find.byKey(PageStorageKey(key));
        await tester.scrollUntilVisible(tile, 300, scrollable: vertical);
        final header = find.descendant(of: tile, matching: find.byType(ListTile)).first;
        await tester.tap(header);
        await tester.pumpAndSettle();
        await tester.ensureVisible(header);
        await tester.tap(header);
        await tester.pumpAndSettle();
      }
      theme.value = i.isEven ? ThemeMode.dark : ThemeMode.light;
      await tester.pumpAndSettle();
      expect(tester.takeException(), isNull);
      await tester.binding.handlePopRoute();
      await tester.pumpAndSettle();
      expect(find.text('فتح المالية'), findsOneWidget);
    }
    await tester.pumpWidget(const SizedBox());
    await display();
    await tester.tap(find.text('فتح المالية'));
    await tester.pumpAndSettle();
    expect(tester.takeException(), isNull);
  });

  testWidgets('لقطة قديمة لا تظهر كتطابق نهائي رغم اكتمال الأرصدة', (tester) async {
    final data = _base();
    final settings = data['settings'] as Map<String, dynamic>;
    settings[ownerMatchesKey] = [
      {
        'id': 'old',
        'at': '2000-01-01T00:00:00Z',
        'actual': {'cash': 20, 'electronic': 0, 'portal': 0},
        'snapshot': {'debt': 8000, 'archivedDebt': 0, 'ownerDue': 0},
      },
    ];
    final s = await tester.runAsync(() async => _open(await _seed(data)));
    await tester.pumpWidget(MaterialApp(home: OwnerLedgerScreen(state: s)));
    await tester.pumpAndSettle();
    expect(find.text('الأرصدة تحتاج تحديثاً'), findsWidgets);
    expect(find.text('الموجودات تساوي مستحقات المالك'), findsNothing);
    expect(tester.takeException(), isNull);
  });

  testWidgets('إلغاء معاينة التصفير لا يحفظ أي ضبط', (tester) async {
    final s = await tester.runAsync(() async => _open(await _seed(_base())));
    await tester.pumpWidget(MaterialApp(home: OwnerLedgerScreen(state: s)));
    await tester.tap(find.text('إدارة البيانات المالية'));
    await tester.pumpAndSettle();
    expect(find.text('تأكيد إعادة الضبط'), findsOneWidget);
    await tester.tap(find.text('إلغاء'));
    await tester.pumpAndSettle();
    expect(s!.financeResetHistory, isEmpty);
    expect(tester.takeException(), isNull);
  });

  testWidgets('زر حفظ المطابقة وزر تم يظلان ظاهرين فوق لوحة iPhone', (tester) async {
    tester.view.physicalSize = const Size(1290, 2796);
    tester.view.devicePixelRatio = 3;
    addTearDown(tester.view.reset);
    await tester.pumpWidget(const MaterialApp(home: OwnerLedgerScreen()));
    await tester.pumpAndSettle();
    expect(find.text('حفظ ومطابقة الأرصدة'), findsOneWidget);
    tester.view.viewInsets = const FakeViewPadding(bottom: 960);
    await tester.pumpAndSettle();
    expect(find.text('تم'), findsOneWidget);
    expect(tester.getBottomLeft(find.text('حفظ ومطابقة الأرصدة')).dy, lessThan(612));
    expect(tester.takeException(), isNull);
  });

  testWidgets('owner view uses one electronic balance and shows a required amount error', (tester) async {
    tester.view.physicalSize = const Size(1290, 2796);
    tester.view.devicePixelRatio = 3;
    addTearDown(tester.view.reset);
    await tester.pumpWidget(const MaterialApp(home: OwnerLedgerScreen()));
    await tester.pumpAndSettle();
    expect(find.text('الماستركارد'), findsNothing);
    expect(find.text('زين كاش'), findsNothing);
    final add = find.text('إضافة حركة');
    await tester.ensureVisible(add);
    await tester.tap(add);
    await tester.pumpAndSettle();
    await tester.tap(find.text('حفظ'));
    await tester.pumpAndSettle();
    expect(find.text('أدخل مبلغاً صحيحاً أكبر من صفر'), findsOneWidget);
    expect(find.text('إضافة حركة مالية'), findsOneWidget);
    await tester.tap(find.text('إلغاء'));
    await tester.pumpAndSettle();
    expect(tester.takeException(), isNull);
  });

  final month = FinRange.month();

  test('portal funding and activation cost stay separate after restart', () async {
    final db = await _seed(_base());
    final s = await _open(db);
    await s.addExpense(category: portalFundingCategory, amount: 22000,
        fundingAccount: FinanceAccount.zainCash);
    await s.recordActivationCharge('S2', 30000, portalCost: 18000,
        chargeNote: 'fixture', paid: true, opId: 'wallet-activation');
    final reopened = await _open(db);
    await reopened.recordActivationCharge('S2', 30000, portalCost: 18000,
        chargeNote: 'fixture', paid: true, opId: 'wallet-activation');
    final totals = reopened.finance.summarize(month);
    expect(totals.fundingFrom(FinanceAccount.zainCash), 22000);
    expect(totals.fundingFrom(FinanceAccount.cash), 0);
    expect(totals.expenses, 0);
    expect(totals.activationCosts, 18000);
  });

  test('unified electronic funding moves assets once and preserves historical observations', () async {
    final db = await _seed(_base());
    final st = await _open(db);
    final now = BaghdadTime.nowWall();
    await st.saveOwnerOpening(now, {BoxAccount.cash: 736000,
      BoxAccount.master: 100000, BoxAccount.zain: 40000, BoxAccount.portal: 19000});
    await st.saveOwnerMatch('observed', {BoxAccount.electronic: 140000, BoxAccount.portal: 19000});
    for (var attempt = 0; attempt < 2; attempt++) {
      await st.addExpense(category: portalFundingCategory, amount: 100000,
          fundingAccount: FinanceAccount.electronic, opId: 'electronic-topup');
    }
    final reopened = await _open(db);
    final expected = reopened.ownerExpectedBalances;
    expect(expected[BoxAccount.electronic], 40000);
    expect(expected[BoxAccount.portal], 119000);
    expect(expected[BoxAccount.electronic]! + expected[BoxAccount.portal]!, 159000);
    expect(reopened.finance.summarize(month).expenses, 0);
    expect(readBoxAmounts(reopened.ownerMatches.first['actual'])[BoxAccount.electronic], 140000);
    expect(readBoxAmounts({'master': 100000}).containsKey(BoxAccount.electronic), false);
    expect(readBoxAmounts({'master': 100000, 'zain': 40000, 'electronic': 0})[BoxAccount.electronic], 0);
  });

  test('legacy actual balances and opening history survive unified finance backup', () async {
    final state = await _open(await _seed(_base()));
    await state.saveOwnerOpening(DateTime.utc(2020, 1, 1),
        {BoxAccount.master: 100000, BoxAccount.zain: 40000});
    await state.saveOwnerMatch('legacy-electronic', {BoxAccount.master: 100000, BoxAccount.zain: 40000});
    await state.saveOwnerOpening(DateTime.utc(2020, 2, 1, 12, 30),
        {BoxAccount.electronic: 0}, includeTime: true);
    final restored = await _open(await _seed(_base()));
    final backup = jsonEncode(state.buildFinanceBackup());
    await restored.restoreFinanceBackup(backup);
    await restored.restoreFinanceBackup(backup);
    expect(restored.ownerExpectedBalances[BoxAccount.electronic], 0);
    expect(readBoxAmounts(restored.ownerMatches.single['actual'])[BoxAccount.electronic], 140000);
    expect(restored.settings[ownerOpeningHistoryKey], hasLength(1));
    expect(restored.ownerEntries, isEmpty);
    expect(restored.transactions, isEmpty);
  });

  test('payment operation is retained after restart and equal independent receipts remain valid', () async {
    final db = await _seed(_base());
    final s = await _open(db);
    await Future.wait([
      s.addPayment('S2', 500, opId: 'first-receipt'),
      s.addPayment('S2', 500, opId: 'first-receipt'),
    ]);
    final reopened = await _open(db);
    await reopened.addPayment('S2', 500, opId: 'first-receipt');
    await reopened.addPayment('S2', 500, opId: 'second-receipt');
    expect(reopened.finance.summarize(month).payments, 1000);
    expect(reopened.debtFor('S2'), 2000);
  });

  test('تسديد مشترك بوابة (بلا عميل محلي) يدخل المقبوض؛ كان يُهمل قبل التوحيد', () async {
    final s = await _open(await _seed(_base()));
    await s.addPayment('S2', 1000, note: 'p');
    expect(s.transactions.where((t) => t['type'] == 'income'), isEmpty,
        reason: 'مخزن البوابة لا مخزن الحركات المحلي');
    expect(s.finance.summarize(month).payments, 1000);
    expect(s.debtFor('S2'), 2000, reason: 'الأرصدة لم تتغير سلوكياً');
  });

  test('مجموع المقبوض = مجموع حركات سجل العمليات المكوّنة له (تسديد + تجديد نقدي)', () async {
    final s = await _open(await _seed(_base()));
    await s.addPayment('S2', 1000);
    await s.addPayment('S1', 2000, username: 'ahmed');
    await s.recordActivation(
        subscription: {
          'self': {'id': 'S1'},
          'username': 'ahmed',
          'customer': {'displayValue': 'أحمد'},
        },
        onDebt: false,
        amount: 20000);
    await s.recordActivation(
        subscription: {
          'self': {'id': 'S1'},
          'username': 'ahmed',
          'customer': {'displayValue': 'أحمد'},
        },
        onDebt: true,
        amount: 35000);
    final e = s.finance;
    final sum = e.summarize(month);
    expect(sum.payments, 3000);
    expect(sum.cashActivations, 20000);
    expect(sum.collected, 23000);
    expect(sum.debtActivationsCount, 1);
    expect(_sum(e.query(range: month, kinds: finCollectedKinds)), sum.collected);
    expect(sum.payers, 2, reason: 'S1 مرة واحدة رغم تسديد + تجديد نقدي');
    final rep = s.financeReport();
    final legacy = rep['legacyFormulas'] as Map;
    expect(legacy['collectedMonth'], 2000, reason: 'القديم: محلي income فقط');
    expect((rep['unifiedMonth'] as Map)['collected'], 23000);
  });

  test('كل عملية جديدة لها opId فريد حتى مع 20 عملية متزامنة', () async {
    final s = await _open(await _seed(_base()));
    await Future.wait([
      for (var i = 1; i <= 20; i++)
        s.addPayment(i.isEven ? 'S2' : 'S1', i * 100.0, username: i.isEven ? null : 'ahmed')
    ]);
    final e = s.finance;
    expect(e.txs.where((t) => t.kind == FinKind.payment).length, 20);
    final ids = e.txs.map((t) => '${t.raw['opId']}').toList();
    expect(ids.every((x) => x.startsWith('op_')), isTrue);
    expect(ids.toSet().length, ids.length);
    expect(e.summarize(month).payments, 100.0 * (20 * 21 / 2));
    expect(e.issues.where((i) => i.code == 'duplicate' || i.code == 'conflict'), isEmpty);
  });

  test('حذف عملية يثبّت المحذوف: الدمج من نسخة قديمة لا يعيدها ولا يكررها', () async {
    final s = await _open(await _seed(_base()));
    await s.addPayment('S2', 1000, note: 'a');
    await s.addPayment('S2', 500, note: 'b');
    final old = jsonDecode(jsonEncode(s.exportBackup())) as Map<String, dynamic>;
    final victim = (s.settings['ftthHistory'] as List)
        .cast<Map>()
        .firstWhere((h) => h['description'] == 'a');
    expect(await s.deleteOperation(portal: true, id: '${victim['id']}'), 1);
    expect(s.finance.summarize(month).payments, 500);
    await s.importBackup(old, merge: true);
    await s.importBackup(old, merge: true); // مرتين: لا تكرار
    expect(s.finance.summarize(month).payments, 500);
    expect((s.settings['ftthHistory'] as List).length, 1);
    expect((s.settings['deletedOpIds'] as List).contains('${victim['id']}'), isTrue);
  });

  test('الدمج يحفظ حركات سجل البوابة التي انفرد بها الجهاز الآخر', () async {
    final s = await _open(await _seed(_base()));
    await s.addPayment('S2', 1000);
    final incoming = jsonDecode(jsonEncode(s.exportBackup())) as Map<String, dynamic>;
    (incoming['settings'] as Map)['ftthHistory'] = [
      {
        'id': '1700000000000001',
        'opId': 'op_remote_1',
        'subId': 'S9',
        'type': 'income',
        'amount': 4000,
        'createdAt': DateTime.now().toUtc().toIso8601String(),
        'description': 'من الجهاز الآخر',
      }
    ];
    incoming['transactions'] = [];
    await s.importBackup(incoming, merge: true);
    expect(s.finance.summarize(month).payments, 5000);
    expect((s.settings['ftthHistory'] as List).length, 2);
  });

  test('الأشهر المقفلة لا تتغير بصمت عند الدمج؛ يُسجَّل التعارض', () async {
    final s = await _open(await _seed(_base()));
    await s.closeMonth(month: '2025-01', ownerDue: 0, ownerPaid: 0);
    final keep = s.closedPeriods.first['collected'];
    final incoming = jsonDecode(jsonEncode(s.exportBackup())) as Map<String, dynamic>;
    ((incoming['closedPeriods'] as List).first as Map)['collected'] = 999999;
    await s.importBackup(incoming, merge: true);
    expect(s.closedPeriods.first['collected'], keep);
    expect((s.settings['financeMergeConflicts'] as List).any((c) => (c as Map)['kind'] == 'closedPeriod'), isTrue);
  });

  test('استرجاع نسخة مالية قديمة يحفظ الحركات والأرصدة الأحدث', () async {
    final s = await _open(await _seed(_base()));
    await s.addPayment('S2', 1000);
    await s.addPayment('S1', 2000, username: 'ahmed');
    final backup = jsonDecode(jsonEncode(s.buildFinanceBackup())) as Map<String, dynamic>;
    final before = s.finance.summarize(month).collected;
    await s.addPayment('S2', 9999);
    await s.addDebtOp('S1', 700, opId: 'op-y');
    final newest = s.finance.summarize(month).collected;
    final d1 = s.debtFor('S1', username: 'ahmed'), d2 = s.debtFor('S2');
    expect(newest, isNot(before));
    final missing = await s.restoreFinanceBackup(jsonEncode(backup));
    expect(missing, isEmpty);
    expect(s.finance.summarize(month).collected, newest);
    expect(s.debtFor('S1', username: 'ahmed'), d1);
    expect(s.debtFor('S2'), d2);
  });

  test('تصحيح التدقيق المؤكد يُحفظ مرة واحدة مع الأصل والنسخة', () async {
    final st = _base();
    st['customers'] = [
      for (final (id, portal) in [
        ('h', '11516856'), ('f', '11517000'), ('p', '11865738'),
      ])
        {'id': id, 'portalSubscriptionId': portal, 'ledgerV': 1},
    ];
    st['transactions'] = [
      for (final (id, customer, type, amount) in [
        ('1', 'h', 'income', 35000), ('2', 'f', 'income', 35000),
        ('3', 'p', 'charge', 45000), ('4', 'p', 'waiver', 10000),
      ])
        {'id': id, 'customerId': customer, 'type': type, 'amount': amount,
          'createdAt': '2026-12-03T09:00:00Z', 'description': 'original'},
    ];
    final db = await _seed(st);
    final s = await _open(db);
    final confirmed = s.auditCorrectionPlan();
    expect(confirmed.ok, isTrue);
    final first = s.applyAuditCorrections(confirmed: confirmed);
    final second = expectLater(
        s.applyAuditCorrections(confirmed: confirmed), throwsStateError);
    await first;
    await second;

    final reopened = await _open(db);
    expect(reopened.transactions, hasLength(6));
    final corrected = reopened.transactions.singleWhere((t) => t['id'] == '4');
    expect(corrected['type'], 'income');
    expect(corrected['priorDebtPayment'], isTrue);
    final audit = reopened.settings['auditCorrections'] as Map;
    expect((audit.values.single as Map)['original']['description'], 'original');
    expect(reopened.auditCorrectionPlan().ok, isFalse);
    expect(reopened.finance.summarize(FinRange.monthOf('2026-12')).priorDebtCollected,
        10000);
    final raw = await openDatabase('${await getDatabasesPath()}/$db');
    final snapshots = await raw.query('app_backup_history');
    expect(snapshots, hasLength(1));
    final previous = jsonDecode(snapshots.single['json'] as String) as Map;
    expect((previous['transactions'] as List).last['type'], 'waiver');
  });

  test('نسخة تالفة تُرفض ولا يتغير شيء', () async {
    final s = await _open(await _seed(_base()));
    await s.addPayment('S2', 1000);
    final backup = jsonDecode(jsonEncode(s.buildFinanceBackup())) as Map<String, dynamic>;
    ((backup['payload'] as Map)['settings'] as Map)['ftthHistory'] = [];
    await expectLater(s.restoreFinanceBackup(jsonEncode(backup)), throwsFormatException);
    expect(s.finance.summarize(month).payments, 1000);
  });

  test('نسخة مالية تلقائية تؤخذ مرة واحدة قبل أي تعديل ولا تحوي بطاقات', () async {
    final db = await _seed(_base());
    final a = await _open(db);
    final j1 = await a.autoFinanceBackupJson();
    expect(j1, isNotNull);
    await a.addPayment('S2', 1000);
    final b = await _open(db);
    expect(await b.autoFinanceBackupJson(), j1, reason: 'لا تُستبدل');
    final low = j1!.toLowerCase();
    for (final k in ['cvv', 'cardnumber', 'password', 'token']) {
      expect(low.contains(k), isFalse, reason: k);
    }
  });

  test('تسديد بوقت قبل منتصف الليل ببغداد يُنسب لنفس اليوم لا لليوم التالي', () async {
    final st = _base();
    // 2026-03-31T20:30Z = 23:30 بغداد (31 آذار)؛ 21:30Z = 00:30 نيسان
    st['transactions'] = [
      {'id': '10', 'customerId': 'c1', 'type': 'income', 'amount': 100, 'createdAt': '2026-03-31T20:30:00Z', 'date': '2026-03-31'},
      {'id': '11', 'customerId': 'c1', 'type': 'income', 'amount': 200, 'createdAt': '2026-03-31T21:30:00Z', 'date': '2026-03-31'},
    ];
    final s = await _open(await _seed(st));
    expect(s.finance.summarize(FinRange.monthOf('2026-03')).payments, 100);
    expect(s.finance.summarize(FinRange.monthOf('2026-04')).payments, 200);
  });

  test('حركات قديمة بلا معرّف متطابقة لا تُدمج ولا تضيع عند الحفظ', () async {
    final st = _base();
    final rec = {'customerId': 'c1', 'type': 'income', 'amount': 500, 'createdAt': '2026-02-03T08:00:00Z', 'date': '2026-02-03', 'description': ''};
    st['transactions'] = [Map<String, dynamic>.from(rec), Map<String, dynamic>.from(rec)];
    final db = await _seed(st);
    final s = await _open(db);
    await s.addPayment('S2', 1);
    final again = await _open(db);
    expect(again.transactions.where((t) => t['amount'] == 500).length, 2);
  });

  test('تقرير المطابقة: عدد المخزنين والمجاميع والديون', () async {
    final s = await _open(await _seed(_base()));
    await s.addPayment('S2', 1000);
    await s.addPayment('S1', 2000, username: 'ahmed');
    await s.addExpense(category: 'أخرى', amount: 300);
    final r = s.financeReport();
    final eng = r['engine'] as Map;
    expect(eng['localCount'], 2);
    expect(eng['portalCount'], 1);
    expect((eng['totals'] as Map)['expenses'], 300);
    expect((eng['debts'] as Map)['totalDebt'], s.totalDebt);
    expect(eng.containsKey('duplicates'), isTrue);
    expect(eng.containsKey('conflicts'), isTrue);
    expect(eng.containsKey('unattributed'), isTrue);
  });

  test('الكاش: نفس المحرك يعاد حتى تتغير البيانات', () async {
    final s = await _open(await _seed(_base()));
    final a = s.finance;
    expect(identical(a, s.finance), isTrue);
    await s.addPayment('S2', 1);
    expect(identical(a, s.finance), isFalse);
  });
}

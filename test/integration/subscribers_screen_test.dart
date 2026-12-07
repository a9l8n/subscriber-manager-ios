// اختبار واجهة صفحة المشتركين: كل الثيمات الستة + الفاتح، عرضان (430 و360)،
// أسماء طويلة، ومطابقة أعداد الإحصائيات مع نتائج الفلاتر. (بيانات حقيقية من AppState)
@Tags(['integration'])
library;

import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:intl/date_symbol_data_local.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';
import 'package:wakeel_app/core/theme.dart';
import 'package:wakeel_app/screens/debt_control_screen.dart';
import 'package:wakeel_app/services/smart/debt_service_policy.dart';
import 'package:wakeel_app/screens/subscribers_screen.dart';
import 'package:wakeel_app/services/app_state.dart';
import 'package:wakeel_app/services/ftth_api.dart';
import 'package:wakeel_app/services/smart/smart_index.dart';

class _ServiceFixture extends FtthApi {
  _ServiceFixture() : super(client: MockClient((_) async => http.Response('{}', 404)));

  final suspended = <String>{'p3'};
  final requests = <String>[];

  @override
  Future<bool?> subscriptionSuspended(String subscriptionId, String customerId) async =>
      suspended.contains(subscriptionId);

  @override
  Future<void> suspendSubscription(String subscriptionId) async {
    requests.add('stop:$subscriptionId');
    suspended.add(subscriptionId);
  }

  @override
  Future<void> unsuspendSubscription(String subscriptionId) async {
    requests.add('resume:$subscriptionId');
    suspended.remove(subscriptionId);
  }
}

int _n = 0;

String _day(int offset) =>
    DateTime.now().add(Duration(days: offset)).toIso8601String();

Future<String> _seed(Map<String, dynamic> state) async {
  final name = 'ui_${DateTime.now().microsecondsSinceEpoch}_${_n++}.db';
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

Map<String, dynamic> _row(String id, String name, int days, bool online) => {
      'self': {'id': id},
      'customer': {'id': 'c$id', 'displayValue': name},
      'username': 'user$id',
      'expires': _day(days),
      'hasActiveSession': online,
      'status': days < 0 ? 'Expired' : 'Active',
      'bundle': {'displayValue': 'Fiber 35'},
    };

Map<String, dynamic> _data() => {
      'customers': [
        {
          'id': 'a',
          'portalSubscriptionId': 'p1',
          'name': 'محمد عبد الرحمن عبد الله الحسيني البغدادي الطويل جداً',
          'openingDebt': 0,
          'debt': 1250000,
          'renewalDate': _day(20),
        },
        {
          'id': 'b',
          'portalSubscriptionId': 'p2',
          'name': 'علي',
          'openingDebt': 0,
          'debt': 0,
          'renewalDate': _day(2),
        },
        {
          'id': 'c',
          'portalSubscriptionId': 'p3',
          'name': 'سيف علي كريم',
          'openingDebt': 0,
          'debt': 35000,
          'renewalDate': _day(-5),
        },
        {
          'id': 'd',
          'portalSubscriptionId': 'p4',
          'name': 'أحمد جاسم',
          'openingDebt': 0,
          'debt': 0,
          'renewalDate': _day(30),
        },
      ],
      'transactions': [],
      'closedPeriods': [],
      'settings': <String, dynamic>{},
    };

ThemeData _theme(ThemePalette p) => ThemeData(
      useMaterial3: true,
      brightness: Brightness.dark,
      scaffoldBackgroundColor: p.bg,
      colorScheme:
          ColorScheme.fromSeed(seedColor: p.primary, brightness: Brightness.dark)
              .copyWith(
        primary: p.primary,
        onPrimary: p.onPrimary,
        surface: p.surface,
        onSurface: p.text,
        outline: p.outline,
        outlineVariant: p.outline,
      ),
    );

ThemeData _light() => ThemeData(
      useMaterial3: true,
      colorScheme: ColorScheme.fromSeed(seedColor: const Color(0xFF2F6BE8)),
    );

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  setUpAll(() async {
    await initializeDateFormatting('en');
    sqfliteFfiInit();
    databaseFactory = databaseFactoryFfi;
  });

  Future<AppState> open(WidgetTester tester, {FtthApi? api}) async {
    late AppState s;
    await tester.runAsync(() async {
      final db = await _seed(_data());
      s = AppState.forTest(
          api: api ?? FtthApi(
              client: MockClient((r) async => http.Response('{}', 404))),
          dbName: db);
      s.notifier = (id, t, b, {String payload = ''}) async {};
      await s.loadLocal();
    });
    expect(s.customers, hasLength(4));
    // مشتركو المشروع الوطني (الواجهة تعرضهم فقط)
    s.subs = [
      _row('p1', 'محمد عبد الرحمن عبد الله الحسيني البغدادي الطويل جداً', 20, true),
      _row('p2', 'علي', 2, false),
      _row('p3', 'سيف علي كريم', -5, false),
      _row('p4', 'أحمد جاسم', 30, true),
    ];
    return s;
  }

  Future<void> show(WidgetTester tester, AppState s, ThemeData theme,
      Size logical) async {
    tester.view.devicePixelRatio = 3;
    tester.view.physicalSize = logical * 3;
    addTearDown(tester.view.reset);
    await tester.pumpWidget(MaterialApp(
      theme: theme,
      builder: (c, child) =>
          Directionality(textDirection: TextDirection.rtl, child: child!),
      home: Scaffold(body: SubscribersScreen(state: s)),
    ));
    await tester.pump();
  }

  /// يعيد القائمة للأعلى ثم يمرّر لأسفل حتى يظهر [target] (يفشل إن لم يوجد أصلاً).
  Future<void> reveal(WidgetTester tester, Finder target) async {
    // أقرب Scrollable لبطاقات المشتركين (وليس شريط الفلاتر الأفقي)
    final scrollable = find
        .ancestor(
            of: find.byType(Dismissible).first, matching: find.byType(Scrollable))
        .first;
    final pos = tester.state<ScrollableState>(scrollable).position;
    pos.jumpTo(pos.minScrollExtent);
    await tester.pump();
    await tester.scrollUntilVisible(target, 200,
        scrollable: scrollable, maxScrolls: 80);
  }

  String tileCount(WidgetTester tester, String label) {
    final tile = find
        .ancestor(of: find.text(label).first, matching: find.byType(InkWell))
        .first;
    final t = find.descendant(of: tile, matching: find.byType(Text)).first;
    return tester.widget<Text>(t).data!;
  }

  testWidgets('كل الثيمات والعرضان والبطاقتان: بلا تداخل أو أخطاء رسم',
      (tester) async {
    final s = await open(tester);
    expect(SmartIndex.of(s).rows, hasLength(4));
    for (final detailed in [false, true]) {
      await tester.runAsync(() => s.setSetting(
          'subscribersUi', {'mode': 'all', 'card': detailed ? 'detailed' : 'compact'}));
      for (final size in const [Size(430, 932), Size(360, 640)]) {
        for (final theme in [..._palettes(), _light()]) {
          await show(tester, s, theme, size);
          expect(tester.takeException(), isNull,
              reason: '$size detailed=$detailed');
          expect(find.byType(Dismissible), findsWidgets);
          // القائمة كسولة (SliverList.builder): الصف قد يكون خارج مساحة العرض،
          // فنمرّر فعلياً حتى يظهر ثم نتحقق من وجوده (لا تخفيف للتحقق).
          await reveal(tester, find.textContaining('محمد عبد الرحمن'));
          expect(find.textContaining('محمد عبد الرحمن'), findsWidgets);
          await reveal(tester, find.text('علي'));
          expect(find.text('علي'), findsWidgets);
        }
      }
    }
  });

  testWidgets('أعداد الإحصائيات = عدد الصفوف عند الضغط على الفلتر', (tester) async {
    final s = await open(tester);
    await show(tester, s, _theme(AppTheme.palettes.first), const Size(430, 932));
    expect(find.byType(Dismissible), findsNWidgets(4));
    expect(find.textContaining('إدارة 4 مشترك'), findsOneWidget);
    final c = SmartIndex.of(s).counts();
    expect(c.debtors, 2);
    expect(c.expired, 1);
    expect(c.nearEnd, 1);
    expect(c.online, 2);
    expect(c.offline, 1); // المنتهي لا يُعدّ غير متصل

    expect(tileCount(tester, 'مدينون'), '2');
    await tester.tap(find.text('مدينون'));
    await tester.pump();
    expect(find.byType(Dismissible), findsNWidgets(2));
    expect(find.textContaining('2 نتيجة'), findsOneWidget);

    // جمع الفلاتر دون تعارض: مدينون + منتهي = 1
    expect(tileCount(tester, 'منتهي'), '1');
    await tester.tap(find.text('منتهي').first);
    await tester.pump();
    expect(find.byType(Dismissible), findsNWidgets(1));
    expect(find.text('سيف علي كريم'), findsWidgets);
    // إلغاء الفلاتر
    await tester.tap(find.text('منتهي').first);
    await tester.tap(find.text('مدينون'));
    await tester.pump();
    expect(find.byType(Dismissible), findsNWidgets(4));
    expect(tester.takeException(), isNull);
  });

  testWidgets('البحث المحلي والبحث الذكي بالعربية', (tester) async {
    final s = await open(tester);
    await show(tester, s, _theme(AppTheme.palettes.first), const Size(430, 932));
    await tester.enterText(find.byType(TextField), 'سيف');
    await tester.pump(const Duration(milliseconds: 300));
    expect(find.byType(Dismissible), findsNWidgets(1));
    expect(tileCount(tester, 'مدينون'), '1');

    await tester.enterText(find.byType(TextField), 'المدينين المنتهية اشتراكاتهم');
    await tester.pump(const Duration(milliseconds: 300));
    expect(find.byType(Dismissible), findsNWidgets(1));

    await tester.enterText(find.byType(TextField), 'المشتركين غير المتصلين');
    await tester.pump(const Duration(milliseconds: 300));
    expect(find.byType(Dismissible), findsNWidgets(1));
    expect(find.text('علي'), findsWidgets);
    expect(tester.takeException(), isNull);
  });

  testWidgets('أوضاع مساحة العمل: الأولوية تضم من يحتاج متابعة فقط', (tester) async {
    final s = await open(tester);
    await show(tester, s, _theme(AppTheme.palettes.first), const Size(430, 932));
    await tester.tap(find.byTooltip('فلاتر متقدمة'));
    await tester.pumpAndSettle();
    expect(find.text('الأولوية 3'), findsOneWidget);
    await tester.tap(find.text('الأولوية 3'));
    await tester.binding.handlePopRoute();
    await tester.pumpAndSettle();
    expect(find.byType(Dismissible), findsNWidgets(3));
    expect(find.text('أحمد جاسم'), findsNothing);
    await tester.tap(find.byTooltip('فلاتر متقدمة'));
    await tester.pumpAndSettle();
    await tester.tap(find.widgetWithText(ChoiceChip, 'الكل').first);
    await tester.binding.handlePopRoute();
    await tester.pumpAndSettle();
    expect(find.byType(Dismissible), findsNWidgets(4));
  });

  testWidgets('مجموعة المديونين تقطع ثم تستأنف فقط الخدمة التي أوقفتها بسبب الدين', (tester) async {
    final api = _ServiceFixture();
    final state = await open(tester, api: api);
    state.partnerId = 'synthetic';
    state.lastRefreshAt = DateTime.now();
    state.subs[2]['expires'] = _day(20);
    state.subs[2]['status'] = 'Active';
    final debtBefore = state.totalDebt;
    await tester.runAsync(() => state.setSubscriptionSuspended('p3', true));
    await tester.pumpWidget(MaterialApp(home: DebtControlScreen(state: state)));
    await tester.pumpAndSettle();
    await tester.tap(find.text('تحديد النتائج'));
    await tester.pump();

    Future<void> apply(String action) async {
      await tester.tap(find.text(action));
      await tester.pumpAndSettle();
      await tester.tap(find.text('تأكيد التنفيذ'));
      final deadline = DateTime.now().add(const Duration(seconds: 20));
      while (DateTime.now().isBefore(deadline)) {
        await tester.pump(const Duration(milliseconds: 20));
        if (find.text('إيقاف الطلبات المتبقية').evaluate().isEmpty) {
          break;
        }
        await tester.runAsync(() => Future<void>.delayed(
            const Duration(milliseconds: 20)));
      }
      await tester.pumpAndSettle();
      expect(find.text('إيقاف الطلبات المتبقية'), findsNothing);
      expect(state.settings[debtServicePending], isEmpty);
    }

    await apply('إيقاف المحددين');
    expect(api.requests, ['stop:p1']);
    expect(state.subscriptionSuspended('p1'), true);
    expect(state.settings[debtServiceStops], contains('p1'));
    await apply('استئناف المحددين');
    expect(api.requests, ['stop:p1', 'resume:p1']);
    expect(state.subscriptionSuspended('p1'), false);
    expect(state.settings[debtServiceStops], isEmpty);
    expect(state.subscriptionSuspended('p3'), true);
    expect(state.totalDebt, debtBefore);
  });

  testWidgets('قائمة الإجراءات: قطع أو استئناف (واحد فقط)', (tester) async {
    final s = await open(tester);
    await show(tester, s, _theme(AppTheme.palettes.first), const Size(430, 932));
    await tester.tap(find.byIcon(Icons.more_vert_rounded).first);
    await tester.pumpAndSettle();
    expect(find.text('التجديد'), findsOneWidget);
    expect(find.text('كشف الحساب'), findsOneWidget);
    expect(find.text('قطع الخدمة'), findsOneWidget);
    expect(find.text('استئناف الخدمة'), findsNothing);
    expect(tester.takeException(), isNull);
  });
}

List<ThemeData> _palettes() => [for (final p in AppTheme.palettes) _theme(p)];

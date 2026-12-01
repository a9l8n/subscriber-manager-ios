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
import 'package:sqflite/sqflite.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';
import 'package:wakeel_app/core/theme.dart';
import 'package:wakeel_app/screens/subscribers_screen.dart';
import 'package:wakeel_app/services/app_state.dart';
import 'package:wakeel_app/services/ftth_api.dart';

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

Map<String, dynamic> _data() => {
      'customers': [
        {
          'id': 'a',
          'name': 'محمد عبد الرحمن عبد الله الحسيني البغدادي الطويل جداً',
          'openingDebt': 0,
          'debt': 1250000,
          'renewalDate': _day(20),
        },
        {
          'id': 'b',
          'name': 'علي',
          'openingDebt': 0,
          'debt': 0,
          'renewalDate': _day(2),
        },
        {
          'id': 'c',
          'name': 'سيف علي كريم',
          'openingDebt': 0,
          'debt': 35000,
          'renewalDate': _day(-5),
        },
        {
          'id': 'd',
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

  Future<AppState> open(WidgetTester tester) async {
    late AppState s;
    await tester.runAsync(() async {
      final db = await _seed(_data());
      s = AppState.forTest(
          api: FtthApi(
              client: MockClient((r) async => http.Response('{}', 404))),
          dbName: db);
      s.notifier = (id, t, b, {String payload = ''}) async {};
      await s.loadLocal();
    });
    expect(s.customers, hasLength(4));
    expect(s.unmatchedCustomers, hasLength(4));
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

  String tileCount(WidgetTester tester, IconData icon) {
    final col = find.ancestor(
        of: find.byIcon(icon), matching: find.byType(Column)).first;
    final t = find.descendant(of: col, matching: find.byType(Text)).first;
    return tester.widget<Text>(t).data!;
  }

  testWidgets('كل الثيمات والعرضان: بلا تداخل أو أخطاء رسم', (tester) async {
    final s = await open(tester);
    for (final size in const [Size(430, 932), Size(360, 640)]) {
      for (final theme in [..._palettes(), _light()]) {
        await show(tester, s, theme, size);
        expect(tester.takeException(), isNull);
        expect(find.byType(Dismissible), findsWidgets);
        expect(find.text('لا يوجد دين'), findsWidgets);
      }
    }
  });

  testWidgets('أعداد الإحصائيات = عدد الصفوف عند الضغط على الفلتر', (tester) async {
    final s = await open(tester);
    await show(tester, s, _theme(AppTheme.palettes.first), const Size(430, 932));
    expect(find.byType(Dismissible), findsNWidgets(4));
    expect(find.textContaining('إدارة 4 مشترك'), findsOneWidget);

    expect(tileCount(tester, Icons.payments_outlined), '2');
    await tester.tap(find.byIcon(Icons.payments_outlined));
    await tester.pump();
    expect(find.byType(Dismissible), findsNWidgets(2));
    expect(find.textContaining('2 نتيجة'), findsOneWidget);

    // إلغاء الفلتر ثم المنتهي
    await tester.tap(find.byIcon(Icons.payments_outlined));
    await tester.pump();
    expect(tileCount(tester, Icons.event_busy_rounded), '1');
    await tester.tap(find.byIcon(Icons.event_busy_rounded));
    await tester.pump();
    expect(find.byType(Dismissible), findsNWidgets(1));
    expect(find.text('سيف علي كريم'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('البحث المحلي يضيّق القائمة والأعداد', (tester) async {
    final s = await open(tester);
    await show(tester, s, _theme(AppTheme.palettes.first), const Size(430, 932));
    await tester.enterText(find.byType(TextField), 'سيف');
    await tester.pump();
    expect(find.byType(Dismissible), findsNWidgets(1));
    expect(tileCount(tester, Icons.payments_outlined), '1');
  });
}

List<ThemeData> _palettes() => [for (final p in AppTheme.palettes) _theme(p)];

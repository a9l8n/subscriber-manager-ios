// لقطات حقيقية للرئيسية وصفحة المشتركين بكل الثيمات (تُحفظ PNG في SHOT_DIR على CI)
// مع فحص عدم وجود أخطاء رسم/تداخل. الخط العربي (Cairo) يُجلب في CI فقط للصور.
@Tags(['integration'])
library;

import 'dart:convert';
import 'dart:io';
import 'dart:ui' as ui;

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:intl/date_symbol_data_local.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';
import 'package:wakeel_app/core/theme.dart';
import 'package:wakeel_app/screens/home_screen.dart';
import 'package:wakeel_app/screens/subscribers_screen.dart';
import 'package:wakeel_app/services/app_state.dart';
import 'package:wakeel_app/services/ftth_api.dart';

int _n = 0;
String _day(int offset) =>
    DateTime.now().add(Duration(days: offset)).toIso8601String();

Map<String, dynamic> _row(String id, String name, int days, bool online,
        {String user = ''}) =>
    {
      'self': {'id': id},
      'customer': {'id': 'c$id', 'displayValue': name},
      'username': user.isEmpty ? 'user$id' : user,
      'expires': _day(days),
      'hasActiveSession': online,
      'status': days < 0 ? 'Expired' : 'Active',
      'bundle': {'displayValue': 'Fiber 35'},
    };

final _names = <(String, int, bool, double)>[
  ('محمد عبد الرحمن عبد الله الحسيني البغدادي الطويل جداً', 20, true, 1250000),
  ('علي', 2, false, 0),
  ('سيف علي كريم', -5, false, 35000),
  ('أحمد جاسم', 30, true, 0),
  ('زينب حسين', 1, true, 15000),
  ('مصطفى كاظم', 0, false, 0),
  ('نور الهدى', -1, false, 0),
  ('حيدر ناصر', 12, true, 90000),
];

Map<String, dynamic> _state() => {
      'customers': [
        for (var i = 0; i < _names.length; i++)
          {
            'id': 'x$i',
            'portalSubscriptionId': 'p$i',
            'name': _names[i].$1,
            'openingDebt': 0,
            'debt': _names[i].$4,
            'renewalDate': _day(_names[i].$2),
          },
      ],
      'transactions': [
        {
          'id': 't1',
          'type': 'income',
          'amount': 25000,
          'createdAt': DateTime.now().toIso8601String(),
        },
        {
          'id': 't2',
          'type': 'expense',
          'amount': 8000,
          'createdAt': DateTime.now().toIso8601String(),
        },
      ],
      'closedPeriods': [],
      'settings': <String, dynamic>{},
    };

List<Map<String, dynamic>> _subs() => [
      for (var i = 0; i < _names.length; i++)
        _row('p$i', _names[i].$1, _names[i].$2, _names[i].$3),
    ];

Future<String> _seed(Map<String, dynamic> state) async {
  final name = 'shot_${DateTime.now().microsecondsSinceEpoch}_${_n++}.db';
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

bool _fontLoaded = false;

ThemeData _dark(ThemePalette p) => ThemeData(
      useMaterial3: true,
      brightness: Brightness.dark,
      fontFamily: _fontLoaded ? 'Cairo' : null,
      scaffoldBackgroundColor: p.bg,
      colorScheme:
          ColorScheme.fromSeed(seedColor: p.primary, brightness: Brightness.dark)
              .copyWith(
        primary: p.primary,
        onPrimary: p.onPrimary,
        surface: p.surface,
        onSurface: p.text,
        onSurfaceVariant: p.muted,
        outline: p.outline,
        outlineVariant: p.outline,
        surfaceContainerHighest: p.tile,
      ),
    );

ThemeData _light() => ThemeData(
      useMaterial3: true,
      fontFamily: _fontLoaded ? 'Cairo' : null,
      scaffoldBackgroundColor: const Color(0xFFF4F1EA),
      colorScheme: ColorScheme.fromSeed(seedColor: const Color(0xFF2F6BE8))
          .copyWith(surface: Colors.white),
    );

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  final shotDir = Platform.environment['SHOT_DIR'] ?? '';

  setUpAll(() async {
    await initializeDateFormatting('en');
    sqfliteFfiInit();
    databaseFactory = databaseFactoryFfi;
    final f = File('test/fonts/Cairo.ttf');
    if (f.existsSync() && f.lengthSync() > 10000) {
      try {
        final loader = FontLoader('Cairo')
          ..addFont(Future.value(ByteData.sublistView(f.readAsBytesSync())));
        await loader.load();
        _fontLoaded = true;
      } catch (_) {}
    }
    if (shotDir.isNotEmpty) Directory(shotDir).createSync(recursive: true);
  });

  final themes = <String, ThemeData>{
    for (final p in AppTheme.palettes) p.id: _dark(p),
    'light': _light(),
  };

  Future<void> snap(WidgetTester tester, GlobalKey key, String name) async {
    if (shotDir.isEmpty) return;
    await tester.runAsync(() async {
      final boundary =
          key.currentContext!.findRenderObject()! as RenderRepaintBoundary;
      final image = await boundary.toImage(pixelRatio: 2);
      final data = await image.toByteData(format: ui.ImageByteFormat.png);
      File('$shotDir/$name.png').writeAsBytesSync(data!.buffer.asUint8List());
    });
  }

  Future<void> pumpScreen(WidgetTester tester, GlobalKey key, ThemeData theme,
      Size logical, Widget child) async {
    tester.view.devicePixelRatio = 2;
    tester.view.physicalSize = logical * 2;
    addTearDown(tester.view.reset);
    await tester.pumpWidget(RepaintBoundary(
      key: key,
      child: MaterialApp(
        theme: theme,
        debugShowCheckedModeBanner: false,
        builder: (c, w) =>
            Directionality(textDirection: TextDirection.rtl, child: w!),
        home: Scaffold(body: child),
      ),
    ));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 700));
  }

  testWidgets('لقطات صفحة المشتركين: كل الثيمات، مختصرة وتفصيلية', (tester) async {
    late AppState s;
    await tester.runAsync(() async {
      final db = await _seed(_state());
      s = AppState.forTest(
          api: FtthApi(client: MockClient((r) async => http.Response('{}', 404))),
          dbName: db);
      s.notifier = (id, t, b, {String payload = ''}) async {};
      await s.loadLocal();
      s.subs = _subs();
      s.lastRefreshAt = DateTime.now().subtract(const Duration(minutes: 3));
    });
    final key = GlobalKey();
    for (final detailed in [false, true]) {
      await tester.runAsync(() => s.setSetting('subscribersUi',
          {'mode': 'all', 'card': detailed ? 'detailed' : 'compact'}));
      for (final e in themes.entries) {
        await pumpScreen(tester, key, e.value, const Size(430, 932),
            SubscribersScreen(state: s));
        expect(tester.takeException(), isNull, reason: e.key);
        await snap(tester, key, 'subscribers_${e.key}_${detailed ? 'detailed' : 'compact'}');
      }
    }
    await tester.runAsync(() => s.setSetting(
        'subscribersUi', {'mode': 'priority', 'card': 'detailed'}));
    await pumpScreen(tester, key, themes['midnight']!, const Size(360, 780),
        SubscribersScreen(state: s));
    expect(tester.takeException(), isNull);
    await snap(tester, key, 'subscribers_narrow_priority');
  });

  testWidgets('جدول Windows يعرض الأعمدة ويحتفظ بالبحث عند تغيير الحجم',
      (tester) async {
    debugDefaultTargetPlatformOverride = TargetPlatform.windows;
    addTearDown(() => debugDefaultTargetPlatformOverride = null);
    late AppState state;
    await tester.runAsync(() async {
      state = AppState.forTest(
        api: FtthApi(client: MockClient((_) async => http.Response('{}', 404))),
        dbName: await _seed(_state()),
      );
      state.notifier = (id, title, body, {String payload = ''}) async {};
      await state.loadLocal();
      state.subs = _subs();
    });

    final key = GlobalKey();
    await pumpScreen(tester, key, _light(), const Size(1280, 800),
        SubscribersScreen(state: state));
    expect(find.text('RX dBm'), findsOneWidget);
    expect(find.text(_names.first.$1), findsOneWidget);
    expect(tester.takeException(), isNull);
    await snap(tester, key, 'windows_subscribers_light');

    await pumpScreen(tester, key, themes['midnight']!, const Size(1280, 800),
        SubscribersScreen(state: state));
    expect(tester.takeException(), isNull);
    await snap(tester, key, 'windows_subscribers_dark');

    final search = find.byType(TextField).first;
    await tester.sendKeyDownEvent(LogicalKeyboardKey.controlLeft);
    await tester.sendKeyEvent(LogicalKeyboardKey.keyF);
    await tester.sendKeyUpEvent(LogicalKeyboardKey.controlLeft);
    await tester.pump();
    final editable = find.descendant(of: search, matching: find.byType(EditableText));
    expect(tester.widget<EditableText>(editable).focusNode.hasFocus, isTrue);
    await tester.enterText(search, 'زينب');
    await tester.pump(const Duration(milliseconds: 750));
    expect(find.text(_names.first.$1), findsNothing);
    await pumpScreen(tester, key, themes['midnight']!, const Size(780, 800),
        SubscribersScreen(state: state));
    expect(find.text('RX dBm'), findsNothing);
    expect(find.text('زينب'), findsOneWidget);
    expect(tester.takeException(), isNull);
    await tester.pumpWidget(const SizedBox());
  });

  testWidgets('لقطات الرئيسية: كل الثيمات', (tester) async {
    final st = AppState.i;
    st.localState = _state();
    st.subs = _subs();
    st.partnerId = 'partner';
    st.balance = 1850000;
    st.lastRefreshAt = DateTime.now().subtract(const Duration(minutes: 2));
    final key = GlobalKey();
    for (final e in themes.entries) {
      await pumpScreen(tester, key, e.value, const Size(430, 2300),
          HomeScreen(liveChecks: false, onOpenSubscribers: (a, b, c) {}));
      expect(tester.takeException(), isNull, reason: e.key);
      await snap(tester, key, 'home_${e.key}');
    }
    await pumpScreen(tester, key, themes['emerald']!, const Size(360, 2300),
        HomeScreen(liveChecks: false, onOpenSubscribers: (a, b, c) {}));
    expect(tester.takeException(), isNull);
    await snap(tester, key, 'home_narrow_emerald');
    await tester.pumpWidget(const SizedBox());
  });
}

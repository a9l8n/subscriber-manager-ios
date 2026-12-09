// معاينات بصرية (PNG) بخط Cairo المضمَّن، بلا سيرفر ولا شبكة.
//   flutter test tool/preview/screens_preview_test.dart --dart-define=PREVIEW_DIR=<مجلد>
// تشمل: ست ثيمات × فاتح/داكن × عربي/إنجليزي × هاتف/ديسكتوب، وحالات
// (كثيفة، فارغة، تحميل، خطأ، نصوص طويلة). لا تدخل في بوابة الجودة.
@Tags(['preview'])
library;

import 'dart:async';
import 'dart:io';
import 'dart:ui' as ui;

import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:flutter_localizations/flutter_localizations.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:wakeel_app/core/i18n.dart';
import 'package:wakeel_app/core/theme.dart';
import 'package:wakeel_app/screens/inventory/inventory_screen.dart';
import 'package:wakeel_app/screens/inventory/scan_capture_screen.dart';
import 'package:wakeel_app/screens/messaging/central_messaging_screen.dart';
import 'package:wakeel_app/services/central/central_workspace.dart';
import 'package:wakeel_app/services/label_parser.dart';

import 'package:wakeel_app/widgets/zeus_kit.dart';

import 'fixture.dart';

Future<void> _loadIcons() async {
  final icons = FontLoader('MaterialIcons')..addFont(rootBundle.load('fonts/MaterialIcons-Regular.otf'));
  await icons.load();
  // Cairo مضمَّن في pubspec؛ نحمّله صراحةً بأوزانه ليطابق الجهاز.
  final cairo = FontLoader('Cairo');
  for (final w in ['Regular', 'Medium', 'SemiBold', 'Bold', 'ExtraBold']) {
    cairo.addFont(rootBundle.load('assets/fonts/cairo/Cairo-$w.ttf'));
  }
  await cairo.load();
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  const outDir = String.fromEnvironment('PREVIEW_DIR');
  const only = String.fromEnvironment('PREVIEW_ONLY');
  setUpAll(_loadIcons);

  const phone = Size(390, 844);
  const desk = Size(1440, 900);

  Future<void> shot(WidgetTester tester, String name, Widget Function() screen,
      {required ThemeData theme, bool english = false, Size size = phone, Future<void> Function(WidgetTester)? act}) async {
    Tr.lang = english ? 'en' : 'ar';
    tester.view.physicalSize = size * 2;
    tester.view.devicePixelRatio = 2;
    final key = GlobalKey();
    await tester.pumpWidget(RepaintBoundary(
      key: key,
      child: MaterialApp(
        debugShowCheckedModeBanner: false,
        theme: theme,
        locale: Locale(Tr.lang),
        supportedLocales: const [Locale('ar'), Locale('en')],
        localizationsDelegates: const [GlobalMaterialLocalizations.delegate, GlobalWidgetsLocalizations.delegate, GlobalCupertinoLocalizations.delegate],
        builder: (c, child) => Directionality(textDirection: english ? TextDirection.ltr : TextDirection.rtl, child: child!),
        home: screen(),
      ),
    ));
    await tester.pump(const Duration(milliseconds: 400));
    await tester.pump(const Duration(milliseconds: 400));
    if (act != null) {
      await act(tester);
      await tester.pump(const Duration(milliseconds: 500));
      await tester.pump(const Duration(milliseconds: 500));
    }
    await tester.runAsync(() async {
      final boundary = key.currentContext!.findRenderObject() as RenderRepaintBoundary;
      final image = await boundary.toImage(pixelRatio: 1.5);
      final data = await image.toByteData(format: ui.ImageByteFormat.png);
      final dir = Directory(outDir.isEmpty ? 'build/preview' : outDir)..createSync(recursive: true);
      File('${dir.path}/$name.png').writeAsBytesSync(data!.buffer.asUint8List());
    });
    Tr.lang = 'ar';
  }

  ThemeData dk(String id) => AppTheme.darkFor(id, null);
  ThemeData lt(String id) => AppTheme.lightFor(null, id: id);
  final ids = AppTheme.lightPalettes.keys.toList();

  bool want(String g) => only.isEmpty || only == g;

  testWidgets('A: الثيمات الستة × فاتح/داكن × عربي/إنجليزي × هاتف', (tester) async {
    if (!want('themes')) return;
    for (final id in ids) {
      for (final (m, th) in [('dark', dk(id)), ('light', lt(id))]) {
        await shot(tester, 'A_${id}_${m}_ar_phone', () => InventoryScreen(workspace: DemoWorkspace()), theme: th);
        await shot(tester, 'A_${id}_${m}_en_phone', () => InventoryScreen(workspace: DemoWorkspace()), theme: th, english: true);
      }
      await shot(tester, 'A_${id}_dark_ar_desktop', () => InventoryScreen(workspace: DemoWorkspace()), theme: dk(id), size: desk);
      await shot(tester, 'A_${id}_light_en_desktop', () => InventoryScreen(workspace: DemoWorkspace()), theme: lt(id), size: desk, english: true);
    }
  });

  testWidgets('B: كل الشاشات (ميدنايت) × لغة × جهاز × وضع', (tester) async {
    if (!want('screens')) return;
    final inv = CentralInventory(DemoWorkspace());
    final screens = <String, Widget Function()>{
      'products': () => InventoryScreen(workspace: DemoWorkspace()),
      'sales': () => InventoryScreen(workspace: DemoWorkspace(), initialTab: 1),
      'purchases': () => InventoryScreen(workspace: DemoWorkspace(), initialTab: 2),
      'warranty': () => InventoryScreen(workspace: DemoWorkspace(), initialTab: 3),
      'invoice_editor': () => InvoiceEditorScreen(inv: inv, kind: 'sale'),
      'invoice_detail': () => InvoiceDetailScreen(inv: inv, id: 'i1'),
      'scan_review': () => const ScanCaptureScreen(expected: 3, initial: [
            LabelReading(serial: 'ZTEGC1234567', mac: '00:1A:2B:3C:4D:5E', raw: ''),
            LabelReading(serial: 'ZTEGC1234568', mac: '00:1A:2B:3C:4D:5F', raw: ''),
            LabelReading(serial: 'ZTEGC1234568', mac: '', raw: ''),
          ]),
      'messaging': () => CentralMessagingScreen(workspace: DemoWorkspace()),
    };
    for (final e in screens.entries) {
      for (final (dev, size) in [('phone', phone), ('desktop', desk)]) {
        for (final (m, th) in [('dark', dk('midnight')), ('light', lt('midnight'))]) {
          for (final en in [false, true]) {
            await shot(tester, 'B_${e.key}_${m}_${en ? 'en' : 'ar'}_$dev', e.value, theme: th, size: size, english: en);
          }
        }
      }
    }
  });

  testWidgets('C: حالات البيانات', (tester) async {
    if (!want('states')) return;
    for (final mode in DemoMode.values.where((m) => m != DemoMode.big)) {
      for (final (tabName, tab) in [('products', 0), ('sales', 1), ('warranty', 3)]) {
        for (final (m, th) in [('dark', dk('emerald')), ('light', lt('emerald'))]) {
          await shot(tester, 'C_${mode.name}_${tabName}_${m}_phone', () => InventoryScreen(workspace: DemoWorkspace(mode), initialTab: tab), theme: th);
        }
      }
      await shot(tester, 'C_${mode.name}_products_dark_desktop', () => InventoryScreen(workspace: DemoWorkspace(mode)), theme: dk('violet'), size: desk);
      await shot(tester, 'C_${mode.name}_messaging_dark_phone', () => CentralMessagingScreen(workspace: DemoWorkspace(mode)), theme: dk('graphite'));
    }
  });

  testWidgets('D: الفلترة الجديدة (شريط سريع، لوحة متقدمة، عرض مضغوط، بحث)', (tester) async {
    if (!want('filters')) return;
    Future<void> openAdvanced(WidgetTester t) async {
      await t.tap(find.byIcon(Icons.tune_rounded).first);
    }
    Future<void> compact(WidgetTester t) async {
      await t.tap(find.byIcon(Icons.view_headline_rounded).first);
    }
    Future<void> advancedWithLow(WidgetTester t) async {
      await t.tap(find.byType(ZFilter).at(1)); // منخفض (سريع)
      await t.pump(const Duration(milliseconds: 300));
      await t.tap(find.byIcon(Icons.tune_rounded).first);
    }
    for (final en in [false, true]) {
      final l = en ? 'en' : 'ar';
      for (final (m, th) in [('dark', dk('violet')), ('light', lt('emerald'))]) {
        Widget products() => InventoryScreen(workspace: DemoWorkspace(DemoMode.dense));
        await shot(tester, 'D_quick_${m}_${l}_phone', products, theme: th, english: en);
        await shot(tester, 'D_sheet_${m}_${l}_phone', products, theme: th, english: en, act: openAdvanced);
        await shot(tester, 'D_compact_${m}_${l}_phone', products, theme: th, english: en, act: compact);
        await shot(tester, 'D_sheet_active_${m}_${l}_phone', products, theme: th, english: en, act: advancedWithLow);
        await shot(tester, 'D_panel_${m}_${l}_desktop', products, theme: th, english: en, size: desk, act: openAdvanced);
        await shot(tester, 'D_sales_sheet_${m}_${l}_phone', () => InventoryScreen(workspace: DemoWorkspace(DemoMode.dense), initialTab: 1), theme: th, english: en, act: openAdvanced);
      }
    }
  });
}

// معاينات بصرية للشاشات الجديدة (PNG) بخط عربي من النظام، بدون السيرفر.
// تُشغَّل يدوياً لاعتماد الشكل:  flutter test tool/preview/screens_preview_test.dart
//   --dart-define=PREVIEW_DIR=<مجلد الإخراج>
// لا تدخل في بوابة الجودة ولا تمس أي بيانات.
@Tags(['preview'])
library;

import 'dart:io';
import 'dart:typed_data';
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
import 'package:wakeel_app/services/central/central_api_client.dart';
import 'package:wakeel_app/services/central/central_repositories.dart';
import 'package:wakeel_app/services/central/central_session.dart';
import 'package:wakeel_app/services/central/central_workspace.dart';
import 'package:wakeel_app/services/label_parser.dart';

class _Mem implements CentralSessionStore {
  @override
  Future<void> clear() async {}
  @override
  Future<String?> read() async => null;
  @override
  Future<void> save(String token) async {}
}

/// مساحة عمل ببيانات عرض ثابتة (للمعاينة فقط؛ لا شبكة ولا حفظ).
class _Fixture extends CentralWorkspace {
  _Fixture()
      : super(CentralRepositories(
            client: CentralApiClient(
                config: CentralApiConfig([Uri.parse('https://127.0.0.1:1')])),
            store: _Mem()));

  @override
  Future<Map<String, dynamic>> read(String path,
      {Map<String, String>? query}) async {
    if (path.endsWith('/products')) {
      return {
        'items': [
          {'id': 'p1', 'name': 'راوتر ZTE F670L', 'salePrice': 45000, 'minStock': 3, 'barcode': '6921234567890', 'trackSerials': true},
          {'id': 'p2', 'name': 'كيبل فايبر 50م', 'salePrice': 12000, 'minStock': 10, 'barcode': '', 'trackSerials': false},
          {'id': 'p3', 'name': 'موصل SC/APC', 'salePrice': 1500, 'minStock': 50, 'barcode': '', 'trackSerials': false},
        ]
      };
    }
    if (path.endsWith('/stock')) {
      return {
        'items': [
          {'productId': 'p1', 'quantity': 2},
          {'productId': 'p2', 'quantity': 40},
          {'productId': 'p3', 'quantity': 120},
        ]
      };
    }
    if (path.endsWith('/invoices')) {
      return {
        'items': [
          {'id': 'i1', 'number': 1042, 'createdAt': '2026-12-08T10:00:00Z', 'totalMicro': 90000000000, 'dueMicro': 30000000000},
          {'id': 'i2', 'number': 1041, 'createdAt': '2026-12-07T10:00:00Z', 'totalMicro': 45000000000, 'dueMicro': 0},
        ]
      };
    }
    if (path.contains('/invoices/')) {
      return {
        'invoice': {'id': 'i1', 'kind': 'sale', 'totalMicro': 90000000000, 'paidMicro': 60000000000, 'dueMicro': 30000000000, 'profitMicro': 24000000000},
        'items': [
          {'id': 1, 'name': 'راوتر ZTE F670L', 'quantity': 2},
          {'id': 2, 'name': 'كيبل فايبر 50م', 'quantity': 1},
        ]
      };
    }
    if (path.endsWith('/customers') || path.endsWith('/suppliers')) {
      return {'items': [{'id': 'c1', 'name': 'زبون تجريبي'}]};
    }
    if (path.endsWith('/warranty-claims')) {
      return {
        'items': [
          {'id': 'w1', 'unitId': 'ZTEGC1234567', 'status': 'open', 'note': 'لا يوجد إشارة', 'revision': 1},
          {'id': 'w2', 'unitId': 'ZTEGC7654321', 'status': 'replaced', 'note': 'استبدال', 'revision': 2},
        ]
      };
    }
    return {'items': const []};
  }
}

Future<void> _loadFonts() async {
  final bytes = File('C:/Windows/Fonts/segoeui.ttf').readAsBytesSync();
  final bold = File('C:/Windows/Fonts/segoeuib.ttf').readAsBytesSync();
  final loader = FontLoader('Roboto')
    ..addFont(Future.value(ByteData.sublistView(Uint8List.fromList(bytes))))
    ..addFont(Future.value(ByteData.sublistView(Uint8List.fromList(bold))));
  await loader.load();
  final icons = FontLoader('MaterialIcons')
    ..addFont(rootBundle.load('fonts/MaterialIcons-Regular.otf'));
  await icons.load();
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  const outDir = String.fromEnvironment('PREVIEW_DIR');
  setUpAll(_loadFonts);

  Future<void> shot(WidgetTester tester, String name, Widget screen,
      {required ThemeData theme, bool english = false}) async {
    Tr.lang = english ? 'en' : 'ar';
    tester.view.physicalSize = const Size(900, 1700);
    tester.view.devicePixelRatio = 2;
    final key = GlobalKey();
    await tester.pumpWidget(RepaintBoundary(
      key: key,
      child: MaterialApp(
        debugShowCheckedModeBanner: false,
        theme: theme,
        locale: Locale(Tr.lang),
        supportedLocales: const [Locale('ar'), Locale('en')],
        localizationsDelegates: const [
          GlobalMaterialLocalizations.delegate,
          GlobalWidgetsLocalizations.delegate,
          GlobalCupertinoLocalizations.delegate,
        ],
        builder: (c, child) => Directionality(
            textDirection: english ? TextDirection.ltr : TextDirection.rtl,
            child: child!),
        home: screen,
      ),
    ));
    await tester.pump(const Duration(milliseconds: 400));
    await tester.pump(const Duration(milliseconds: 400));
    await tester.runAsync(() async {
      final boundary =
          key.currentContext!.findRenderObject() as RenderRepaintBoundary;
      final image = await boundary.toImage(pixelRatio: 1);
      final data = await image.toByteData(format: ui.ImageByteFormat.png);
      final dir = Directory(outDir.isEmpty ? 'build/preview' : outDir)
        ..createSync(recursive: true);
      File('${dir.path}/$name.png').writeAsBytesSync(data!.buffer.asUint8List());
    });
    Tr.lang = 'ar';
  }

  final dark = AppTheme.darkFor('midnight', null, schemeOnly: true);
  final light = AppTheme.lightFor(null, id: 'midnight', schemeOnly: true);

  testWidgets('معاينات المخزون والمبيعات', (tester) async {
    final inv = CentralInventory(_Fixture());
    for (final (label, theme) in [('dark', dark), ('light', light)]) {
      await shot(tester, 'inventory_products_$label',
          InventoryScreen(workspace: _Fixture()),
          theme: theme);
      await shot(tester, 'invoice_editor_$label',
          InvoiceEditorScreen(inv: inv, kind: 'sale'),
          theme: theme);
      await shot(tester, 'invoice_detail_$label',
          InvoiceDetailScreen(inv: inv, id: 'i1'),
          theme: theme);
      await shot(
          tester,
          'serial_review_$label',
          const ScanCaptureScreen(initial: [
            LabelReading(serial: 'ZTEGC1234567', mac: '00:1A:2B:3C:4D:5E', raw: ''),
            LabelReading(serial: 'ZTEGC1234568', mac: '00:1A:2B:3C:4D:5F', raw: ''),
            LabelReading(serial: 'ZTEGC1234568', mac: '', raw: ''),
          ]),
          theme: theme);
    }
    // الثيمات الفاتحة الستة على شاشة الأصناف.
    for (final id in AppTheme.lightPalettes.keys) {
      await shot(tester, 'light_theme_$id',
          InventoryScreen(workspace: _Fixture()),
          theme: AppTheme.lightFor(null, id: id, schemeOnly: true));
      await shot(tester, 'dark_theme_$id',
          InventoryScreen(workspace: _Fixture()),
          theme: AppTheme.darkFor(id, null, schemeOnly: true));
    }
  });
}

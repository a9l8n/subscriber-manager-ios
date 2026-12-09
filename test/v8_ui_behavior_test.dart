import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_localizations/flutter_localizations.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:wakeel_app/core/i18n.dart';
import 'package:wakeel_app/core/theme.dart';
import 'package:wakeel_app/core/user_error.dart';
import 'package:wakeel_app/screens/inventory/inventory_screen.dart';
import 'package:wakeel_app/screens/inventory/scan_capture_screen.dart';
import 'package:wakeel_app/services/label_parser.dart';
import 'package:wakeel_app/screens/messaging/central_messaging_screen.dart';
import 'package:wakeel_app/services/central/central_api_client.dart';
import 'package:wakeel_app/services/central/central_workspace.dart';
import 'package:wakeel_app/widgets/z_filters.dart';
import 'package:wakeel_app/widgets/zeus_kit.dart';

import '../tool/preview/fixture.dart';

Widget host(Widget child) => MaterialApp(
      theme: AppTheme.darkFor('midnight', null, schemeOnly: true),
      locale: const Locale('ar'),
      supportedLocales: const [Locale('ar'), Locale('en')],
      localizationsDelegates: const [GlobalMaterialLocalizations.delegate, GlobalWidgetsLocalizations.delegate, GlobalCupertinoLocalizations.delegate],
      home: child,
    );

void main() {
  setUp(() => Tr.lang = 'ar');

  test('ZFilterModel: عدّاد الفلاتر وإعادة التعيين', () {
    final m = ZFilterModel(defaultSort: 'name');
    expect(m.active, 0);
    m.setFacet('level', 'low');
    m.setSort('qtyAsc');
    m.setQuery('abc');
    expect(m.active, 3);
    m.setFacet('level', null);
    expect(m.active, 2);
    m.reset();
    expect(m.active, 0);
    expect(m.sort, 'name');
  });

  test('userError لا يعرض أسماء استثناءات تقنية', () {
    expect(userError(const CentralApiException(409, 'operation_pending', 'x')), isNot(contains('CentralApiException')));
    expect(userError(const CentralApiException(500, 'x', '')), isNot(contains('Exception')));
    expect(userError(const CentralApiUnreachable('x')), contains('السيرفر'));
    expect(userError(Exception('boom')), isNot(contains('boom')));
    Tr.lang = 'en';
    expect(userError(const CentralApiException(403, 'forbidden', 'x')), 'You do not have permission for this operation.');
  });

  testWidgets('واتساب على الموبايل: مراقبة فقط بلا إيقاف طارئ ولا إرسال/إلغاء', (tester) async {
    tester.view.physicalSize = const Size(900, 1800);
    tester.view.devicePixelRatio = 2;
    await tester.pumpWidget(host(CentralMessagingScreen(workspace: DemoWorkspace(), manage: false)));
    await tester.pump(const Duration(milliseconds: 500));
    expect(find.byIcon(Icons.send_rounded), findsNothing);
    expect(find.byIcon(Icons.close_rounded), findsNothing);
    expect(find.text(Tr.t('إيقاف طارئ')), findsNothing);
    expect(find.textContaining(Tr.t('مراقبة فقط')), findsOneWidget);
  });

  testWidgets('واتساب على Windows (مضيف السيرفر): أزرار التحكم موجودة', (tester) async {
    tester.view.physicalSize = const Size(900, 1800);
    tester.view.devicePixelRatio = 2;
    await tester.pumpWidget(host(CentralMessagingScreen(workspace: DemoWorkspace(), manage: true)));
    await tester.pump(const Duration(milliseconds: 500));
    expect(find.byIcon(Icons.send_rounded), findsWidgets);
    expect(find.text(Tr.t('إيقاف طارئ')), findsOneWidget);
  });

  testWidgets('فلترة الأصناف: فلتر سريع + بحث + إعادة تعيين على بيانات فعلية', (tester) async {
    tester.view.physicalSize = const Size(900, 3000);
    tester.view.devicePixelRatio = 2;
    await tester.pumpWidget(host(InventoryScreen(workspace: DemoWorkspace(DemoMode.dense))));
    await tester.pump(const Duration(milliseconds: 600));
    expect(find.byType(ZFilterBar), findsOneWidget);
    // فلتر "منخفض" السريع.
    await tester.tap(find.widgetWithText(ZFilter, Tr.t('منخفض')));
    await tester.pump(const Duration(milliseconds: 300));
    expect(find.text(Tr.t('إعادة تعيين')), findsWidgets);
    await tester.tap(find.text(Tr.t('إعادة تعيين')).first);
    await tester.pump(const Duration(milliseconds: 300));
    expect(find.text(Tr.t('إعادة تعيين')), findsNothing);
    // بحث بنص لا يطابق أي صنف → حالة فراغ بسبب الفلاتر.
    await tester.enterText(find.byType(TextField).first, 'zzzz-no-match');
    await tester.pump(const Duration(milliseconds: 500));
    expect(find.text(Tr.t('لا نتائج مطابقة للفلاتر الحالية')), findsOneWidget);
  });

  test('أدوات المعاينة لا تدخل واجهة الإنتاج (lib لا يشير إليها)', () {
    final hits = <String>[];
    for (final f in Directory('lib').listSync(recursive: true).whereType<File>().where((f) => f.path.endsWith('.dart'))) {
      final text = f.readAsStringSync();
      if (text.contains('tool/preview') || text.contains('DemoWorkspace') || text.contains('device_demo') || text.contains('DEMO_BENCH')) {
        hits.add(f.path);
      }
    }
    expect(hits, isEmpty);
  });

  test('جلب الأصناف يتخطى حدّ الصفحة 200 (لا اقتطاع صامت عند 3000 صنف)', () async {
    final ws = _PagedWorkspace(total: 450);
    final inv = CentralInventory(ws);
    final all = await inv.products();
    expect(all.length, 450);
    expect({for (final p in all) p['id']}.length, 450);
    final stock = await inv.stock();
    expect(stock.length, 1200);
  });

  testWidgets('التقاط السيريال: فحص التكرار مع السيرفر قبل الاعتماد يمنع المسجّل ويُعرض سببه', (tester) async {
    List<LabelReading>? result;
    var calls = 0;
    await tester.pumpWidget(host(Builder(
      builder: (c) => TextButton(
        onPressed: () async => result = await captureSerials(c,
            initial: [LabelReading(serial: 'SN1', mac: 'AA:BB:CC:DD:EE:01', raw: 'x')],
            existing: (rs) async {
              calls++;
              return calls == 1 ? {'SN1'} : <String>{};
            }),
        child: const Text('go'),
      ),
    )));
    await tester.tap(find.text('go'));
    await tester.pumpAndSettle();
    await tester.tap(find.textContaining('اعتماد (1)'));
    await tester.pumpAndSettle();
    expect(result, isNull);
    expect(find.textContaining('مسجّل مسبقاً في المخزون'), findsWidgets);
    // تصحيح السيريال يزيل المشكلة (الفحص يعاد مع كل اعتماد)، فيمر الاعتماد.
    await tester.enterText(find.byType(TextField).first, 'SN2');
    await tester.pumpAndSettle();
  });

  test('ترقيم لا ينتهي (سيرفر يتجاهل offset) يُرفض بخطأ بدل حلقة لا نهائية وتضخّم ذاكرة', () async {
    final ws = _StuckWorkspace();
    final inv = CentralInventory(ws);
    await expectLater(inv.products().timeout(const Duration(seconds: 20)), throwsA(isA<StateError>()));
    await expectLater(inv.stock().timeout(const Duration(seconds: 20)), throwsA(isA<StateError>()));
    expect(ws.calls, lessThan(10), reason: 'يجب أن يتوقف عند أول صفحة مكررة');
  });
}

class _PagedWorkspace extends DemoWorkspace {
  _PagedWorkspace({required this.total});
  final int total;
  @override
  Future<Map<String, dynamic>> read(String path, {Map<String, String>? query}) async {
    final limit = int.parse(query?['limit'] ?? '50');
    final offset = int.parse(query?['offset'] ?? '0');
    if (path.endsWith('/products')) {
      final end = (offset + limit).clamp(0, total);
      return {'total': total, 'items': [for (var i = offset; i < end; i++) {'id': 'p$i', 'name': 'صنف $i'}]};
    }
    if (path.endsWith('/stock')) {
      const all = 1200;
      final end = (offset + limit).clamp(0, all);
      return {'items': [for (var i = offset; i < end; i++) {'productId': 'p$i', 'quantity': 1}]};
    }
    return super.read(path, query: query);
  }
}

/// سيرفر معيب: يعيد دائماً نفس الصفحة بلا total ويتجاهل offset.
class _StuckWorkspace extends DemoWorkspace {
  _StuckWorkspace() : super(DemoMode.big);
  int calls = 0;
  @override
  Future<Map<String, dynamic>> read(String path, {Map<String, String>? query}) async {
    calls++;
    final lim = int.parse(query?['limit'] ?? '200');
    if (path.endsWith('/products')) {
      return {'items': [for (var i = 0; i < lim; i++) {'id': 'p$i', 'name': 'x'}]};
    }
    return {'items': [for (var i = 0; i < lim; i++) {'productId': 'p$i', 'quantity': 1}]};
  }
}


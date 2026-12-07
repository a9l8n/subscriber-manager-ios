@Tags(['integration'])
library;

import 'dart:io';
import 'dart:ui' as ui;

import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:intl/date_symbol_data_local.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';
import 'package:wakeel_app/core/theme.dart';
import 'package:wakeel_app/screens/smart_finance_screen.dart';
import 'package:wakeel_app/services/app_state.dart';
import 'package:wakeel_app/services/finance/finance_time.dart';
import 'package:wakeel_app/services/finance/owner_reconciliation.dart';
import 'package:wakeel_app/services/finance/smart_workflow.dart';
import 'package:wakeel_app/services/ftth_api.dart';
import 'package:wakeel_app/widgets/smart_amount_field.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  setUpAll(() => initializeDateFormatting("ar"));

  testWidgets('financial overview and movement form render from a saved ledger',
      (tester) async {
    final screenshots = Platform.environment['SMART_FINANCE_SHOTS'];
    final fontPath = Platform.environment['SMART_FINANCE_FONT'];
    if (fontPath != null) {
      final loader = FontLoader('FinanceTestFont')
        ..addFont(Future.value(
            ByteData.sublistView(File(fontPath).readAsBytesSync())));
      await loader.load();
    }
    final iconPath = Platform.environment['SMART_FINANCE_ICON_FONT'];
    if (iconPath != null) {
      final loader = FontLoader('MaterialIcons')
        ..addFont(Future.value(
            ByteData.sublistView(File(iconPath).readAsBytesSync())));
      await loader.load();
    }
    late AppState state;
    await tester.runAsync(() async {
      sqfliteFfiInit();
      databaseFactory = databaseFactoryFfi;
      state = AppState.forTest(
        api: FtthApi(client: MockClient((_) async => http.Response('{}', 404))),
        dbName: 'smart_finance_ui_${DateTime.now().microsecondsSinceEpoch}.db',
      );
      await state.loadLocal();
      await state.saveOwnerOpening(DateTime(2025), {
        BoxAccount.cash: 0,
        BoxAccount.electronic: 0,
        BoxAccount.portal: 0,
      });
      final month = BaghdadTime.monthKey(BaghdadTime.nowWall());
      for (final (kind, amount) in [
        (WorkKind.rebate, 832000),
        (WorkKind.planSalary, 400000),
        (WorkKind.planRent, 215000),
        (WorkKind.planPower, 50000),
      ]) {
        await state.saveSmartWork(
          id: kind.name,
          kind: kind,
          amount: amount,
          month: month,
          account: kind == WorkKind.rebate ? 'cash' : null,
        );
      }
      await state.saveSmartWork(
        id: 'generator',
        kind: WorkKind.expense,
        amount: 10000,
        month: month,
        account: 'cash',
        expenseCategory: WorkExpenseCategory.generator,
      );
      await state.saveOwnerMatch('actual-count', {
        BoxAccount.cash: 817000,
        BoxAccount.electronic: 0,
      });
    });

    final desktop = Platform.environment['SMART_FINANCE_DESKTOP'] == '1';
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    final key = GlobalKey();
    Future<void> render(ThemeData theme, Size size) async {
      tester.view.physicalSize = size;
      final font = fontPath == null ? null : 'FinanceTestFont';
      await tester.pumpWidget(RepaintBoundary(
        key: key,
        child: MaterialApp(
          debugShowCheckedModeBanner: false,
          theme: theme.copyWith(
            platform: desktop ? TargetPlatform.windows : TargetPlatform.iOS,
            textTheme: theme.textTheme.apply(fontFamily: font),
          ),
          home: SmartFinanceScreen(state: state),
        ),
      ));
      await tester.pumpAndSettle();
    }

    for (final palette in AppTheme.palettes) {
      await render(AppTheme.darkFor(palette.id, null, schemeOnly: true),
          const Size(360, 780));
      expect(tester.takeException(), isNull, reason: palette.id);
    }
    final dark = Platform.environment['SMART_FINANCE_DARK'] == '1';
    await render(
      dark
          ? AppTheme.darkFor(desktop ? 'emerald' : 'midnight', null,
              schemeOnly: true)
          : AppTheme.lightFor(0xFF5B8CFF, schemeOnly: true),
      desktop ? const Size(1366, 850) : const Size(430, 932),
    );

    Future<void> capture(String name) async {
      if (screenshots == null) return;
      await tester.runAsync(() async {
        final boundary =
            key.currentContext!.findRenderObject()! as RenderRepaintBoundary;
        final image = await boundary.toImage(pixelRatio: 1.5);
        final data = await image.toByteData(format: ui.ImageByteFormat.png);
        Directory(screenshots).createSync(recursive: true);
        File('$screenshots/$name.png')
            .writeAsBytesSync(data!.buffer.asUint8List());
        image.dispose();
      });
    }

    expect(find.text('167,000 د.ع'), findsNWidgets(2));
    final personal = find.text('مستحقاتي الشخصية');
    final owner = find.text('المطلوب للمالك');
    expect(tester.getTopLeft(personal).dy, tester.getTopLeft(owner).dy);
    expect(tester.getTopLeft(personal).dx,
        greaterThan(tester.getTopLeft(owner).dx));
    expect(tester.takeException(), isNull);
    await capture('smart-finance-overview');
    await tester.tap(personal);
    await tester.pumpAndSettle();
    expect(find.text('الراتب المستحق'), findsOneWidget);
    expect(find.text('الراتب المدفوع'), findsOneWidget);
    await tester.tap(find.text('تم'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('إضافة حركة مالية'));
    await tester.pumpAndSettle();
    expect(find.text('طريقة الدفع أو القبض'), findsOneWidget);
    expect(find.text('المولدة'), findsOneWidget);
    expect(tester.takeException(), isNull);
    await tester.enterText(
        find.descendant(
          of: find.byType(SmartAmountField),
          matching: find.byType(TextField),
        ),
        '35');
    await tester.pumpAndSettle();
    expect(find.textContaining('35,000 د.ع'), findsWidgets);
    await capture('smart-finance-movement');
    await tester.tap(find.text('رجوع'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('الفلوس المتوفرة عندي'));
    await tester.pumpAndSettle();
    expect(find.text('الفرق وقت الجرد'), findsOneWidget);
    expect(find.text('نقص · 5,000 د.ع'), findsOneWidget);
    await tester.tap(find.text('أسباب محتملة للمراجعة'));
    await tester.pumpAndSettle();
    expect(find.text('راجع الصرفيات المسجّلة وطريقة دفعها.'), findsOneWidget);
    await capture('smart-finance-inventory-review');
    await tester.tap(find.text('تم'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('جرد الفلوس'));
    await tester.pumpAndSettle();
    expect(find.text('حفظ ومطابقة الأرصدة'), findsOneWidget);
    expect(find.text('الرصيد الفعلي'), findsNWidgets(3));
    expect(tester.takeException(), isNull);
    await capture('smart-finance-count');
    Navigator.of(tester.element(find.text('حفظ ومطابقة الأرصدة'))).pop();
    await tester.pumpAndSettle();
    await tester.tap(find.text('سجل الحركات'));
    await tester.pumpAndSettle();
    expect(find.text('صرفية مستقلة'), findsOneWidget);
    if (desktop) {
      await tester.tap(find.text('صرفية مستقلة'));
      await tester.pumpAndSettle();
      expect(find.text('إلغاء موثق'), findsOneWidget);
    }
    await capture('smart-finance-history');
    if (desktop) {
      await tester.tap(find.text('الأعمدة'));
      await tester.pumpAndSettle();
      await tester.tap(find.byTooltip('تقديم المصدر'));
      await tester.pumpAndSettle();
      await tester.drag(find.byType(Slider).first, const Offset(24, 0));
      await tester.tap(find.text('تطبيق'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('المبلغ'));
      await tester.pumpAndSettle();
      final header = find.text('التاريخ');
      expect(header, findsWidgets);
    }
    await tester.enterText(find.byType(TextField), '٨٣٢٬٠٠٠');
    await tester.pumpAndSettle();
    expect(find.text('استلام راجع الشركة'), findsOneWidget);
    expect(find.text('صرفية مستقلة'), findsNothing);
    await tester.enterText(find.byType(TextField), '');
    await tester.pumpAndSettle();
    await tester.tap(find.byTooltip('النوع'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('مدفوع').last);
    await tester.pumpAndSettle();
    expect(
        find.text('صرفية مستقلة'), desktop ? findsNWidgets(2) : findsOneWidget);
    if (desktop) {
      tester.view.physicalSize = const Size(720, 640);
      await tester.pumpAndSettle();
      expect(find.text('تفاصيل الحركة'), findsNothing);
      expect(find.text('صرفية مستقلة'), findsOneWidget);
    }
    expect(find.text('استلام راجع الشركة'), findsNothing);
    expect(tester.takeException(), isNull);
  });
}

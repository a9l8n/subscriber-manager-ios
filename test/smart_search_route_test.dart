import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:wakeel_app/screens/global_search_screen.dart';
import 'package:wakeel_app/screens/settings_screen.dart';

void main() {
  testWidgets('مرادف لون يفتح إعدادات المظهر مباشرة', (tester) async {
    await tester.pumpWidget(const MaterialApp(home: GlobalSearchScreen()));
    await tester.enterText(find.byType(TextField), 'لَوْن');
    await tester.pump(const Duration(milliseconds: 160));
    final result = find.widgetWithText(ListTile, 'المظهر');
    expect(result, findsOneWidget);
    await tester.tap(result);
    await tester.pumpAndSettle();
    expect(find.text('إعدادات العرض'), findsOneWidget);
    expect(find.text('ربط حساب المشروع الوطني'), findsNothing);
    expect(tester.takeException(), isNull);
  });
  testWidgets('بحث فرعي يفتح إعداد تنبيهات الفات دون تنفيذ الإجراء', (tester) async {
    await tester.pumpWidget(const MaterialApp(home: GlobalSearchScreen()));
    await tester.enterText(find.byType(TextField), 'عدد المنقطعين');
    await tester.pump(const Duration(milliseconds: 160));
    await tester.tap(find.widgetWithText(ListTile, 'التنبيهات'));
    await tester.pumpAndSettle();
    expect(find.text('عدد المنقطعين لإطلاق التنبيه'), findsOneWidget);
    expect(find.text('قفل التطبيق ببصمة الوجه'), findsNothing);
    await tester.pageBack();
    await tester.pumpAndSettle();
    expect(find.widgetWithText(ListTile, 'التنبيهات'), findsOneWidget);
    await tester.tap(find.byIcon(Icons.close_rounded));
    await tester.pumpAndSettle();
    expect(tester.widget<TextField>(find.byType(TextField)).controller?.text, isEmpty);
    expect(find.text('ما لقيت نتيجة'), findsNothing);
  });

  testWidgets('إغلاق البحث أثناء انتظار debounce', (tester) async {
    await tester.pumpWidget(const MaterialApp(home: GlobalSearchScreen()));
    await tester.enterText(find.byType(TextField), 'نسخة احتياطية');
    await tester.pumpWidget(const SizedBox());
    await tester.pump(const Duration(milliseconds: 200));
    expect(tester.takeException(), isNull);
  });
  testWidgets('نتيجة أداة حساسة تعرض الإجراء ولا تنفذه', (tester) async {
    var calls = 0;
    final tools = <SettingsTool>[
      (title: 'حذف الحساب', icon: Icons.person, onTap: () { calls++; }),
    ];
    await tester.pumpWidget(MaterialApp(home: GlobalSearchScreen(settingsTools: tools)));
    await tester.enterText(find.byType(TextField), 'حذف الحساب');
    await tester.pump(const Duration(milliseconds: 160));
    await tester.tap(find.widgetWithText(ListTile, 'حذف الحساب'));
    await tester.pumpAndSettle();
    expect(calls, 0);
    expect(tester.widget<ListTile>(find.widgetWithText(ListTile, 'حذف الحساب')).selected, isTrue);
  });
}

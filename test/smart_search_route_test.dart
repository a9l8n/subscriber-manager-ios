import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:wakeel_app/screens/global_search_screen.dart';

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
}

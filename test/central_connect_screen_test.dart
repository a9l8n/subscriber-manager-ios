import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:wakeel_app/screens/central_connect_screen.dart';

void main() {
  setUp(() => SharedPreferences.setMockInitialValues({}));

  testWidgets('شاشة الاتصال: نموذج الاقتران ورفض عنوان غير آمن', (tester) async {
    await tester.pumpWidget(const MaterialApp(
      home: Directionality(
          textDirection: TextDirection.rtl, child: CentralConnectScreen()),
    ));
    await tester.pumpAndSettle();
    expect(find.text('اربط هذا الجهاز بالسيرفر المركزي'), findsOneWidget);
    expect(find.text('رمز الاقتران'), findsOneWidget);

    await tester.tap(find.text('دخول الوكيل'));
    await tester.pumpAndSettle();
    expect(find.text('كلمة المرور'), findsOneWidget);

    await tester.enterText(
        find.widgetWithText(TextField, 'عنوان السيرفر'), 'http://example.com');
    await tester.tap(find.text('اتصال'));
    await tester.pumpAndSettle();
    // عنوان http عام مرفوض قبل أي طلب.
    expect(find.byType(Card), findsWidgets);
    expect(find.text('اتصال'), findsOneWidget);
  });
}

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter_localizations/flutter_localizations.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:wakeel_app/core/theme.dart';
import 'package:wakeel_app/screens/settings_screen.dart';

void main() {
  testWidgets('تفتح إعدادات الرسائل والتنبيهات على iPhone', (tester) async {
    tester.view.physicalSize = const Size(1290, 2796);
    tester.view.devicePixelRatio = 3;
    addTearDown(tester.view.reset);

    await tester.pumpWidget(MaterialApp(
      theme: AppTheme.lightFor(null, schemeOnly: true),
      locale: const Locale('ar'),
      supportedLocales: const [Locale('ar')],
      localizationsDelegates: const [
        GlobalMaterialLocalizations.delegate,
        GlobalWidgetsLocalizations.delegate,
        GlobalCupertinoLocalizations.delegate,
      ],
      home: Scaffold(body: SettingsScreen(onLocalLogout: () {})),
    ));
    await tester.pumpAndSettle();

    final group = find.text('الرسائل والتنبيهات');
    await tester.ensureVisible(group);
    await tester.tap(group);
    await tester.pumpAndSettle();

    expect(find.text('افتح مركز الواتساب الذكي'), findsOneWidget);
    final notificationThreshold = find.text('عدد المنقطعين لإطلاق التنبيه');
    await tester.scrollUntilVisible(notificationThreshold, 300);
    expect(notificationThreshold, findsOneWidget);
    expect(tester.takeException(), isNull);

    await tester.tap(find.byType(BackButton));
    await tester.pumpAndSettle();
    expect(group, findsOneWidget);
    expect(tester.takeException(), isNull);
  }, variant: const TargetPlatformVariant({TargetPlatform.iOS}));
}

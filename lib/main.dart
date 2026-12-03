import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_localizations/flutter_localizations.dart';
import 'package:intl/date_symbol_data_local.dart';

import 'core/theme.dart';
import 'screens/auth_gate.dart';
import 'services/app_state.dart';
import 'services/notification_service.dart';
import 'services/messaging/milano_connect.dart';

/// نقطة دخول التحديث الخلفي (يشغّلها iOS عبر BGAppRefreshTask من AppDelegate).
@pragma('vm:entry-point')
Future<void> backgroundMain() async {
  WidgetsFlutterBinding.ensureInitialized();
  try {
    await initializeDateFormatting('ar');
    await NotificationService.i.init();
    await AppState.i.backgroundCheck();
  } catch (_) {}
  try {
    await const MethodChannel('com.subscribermanager.app/bg').invokeMethod('done');
  } catch (_) {}
}

Future<void> main() async {
  WidgetsFlutterBinding.ensureInitialized();
  // إصلاح خطأ LocaleDataException عند تصدير Excel وتنسيق التواريخ
  await initializeDateFormatting('ar');
  try {
    await NotificationService.i.init();
    await NotificationService.i.requestPermission();
  } catch (_) {}
  // مركز الواتساب: تحميل الإعدادات ومتابعة التسديد/التجديد لإرسال الإلغاء (ما يرسل شي إلا إذا مربوط ومفعّل)
  unawaited(MilanoConnect.i
      .init()
      .then((_) => MilanoConnect.i.attachToApp())
      .catchError((_) {}));
  runApp(const WakeelApp());
}

class WakeelApp extends StatelessWidget {
  const WakeelApp({super.key});
  @override
  Widget build(BuildContext context) => ListenableBuilder(
        listenable: AppState.i,
        builder: (context, _) {
          final isDark = AppState.i.settings['themeMode'] == 'dark';
          return MaterialApp(
            title: 'إدارة المشتركين',
            debugShowCheckedModeBanner: false,
            theme: AppTheme.lightFor(AppState.i.settings['themeAccent']),
            darkTheme: AppTheme.darkFor(AppState.i.settings['themeName'],
                AppState.i.settings['themeAccent']),
            themeMode: isDark ? ThemeMode.dark : ThemeMode.light,
            locale: const Locale('ar'),
            supportedLocales: const [Locale('ar')],
            localizationsDelegates: const [
              GlobalMaterialLocalizations.delegate,
              GlobalWidgetsLocalizations.delegate,
              GlobalCupertinoLocalizations.delegate,
            ],
            home: const AuthGate(),
          );
        },
      );
}

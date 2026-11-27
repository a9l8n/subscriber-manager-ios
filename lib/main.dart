import 'package:background_fetch/background_fetch.dart';
import 'package:flutter/material.dart';
import 'package:flutter_localizations/flutter_localizations.dart';
import 'package:intl/date_symbol_data_local.dart';

import 'core/theme.dart';
import 'screens/auth_gate.dart';
import 'services/app_state.dart';
import 'services/notification_service.dart';

@pragma('vm:entry-point')
void backgroundFetchHeadless(HeadlessTask task) async {
  final id = task.taskId;
  if (task.timeout) {
    BackgroundFetch.finish(id);
    return;
  }
  try {
    await NotificationService.i.init();
    await AppState.i.backgroundCheck();
  } catch (_) {}
  BackgroundFetch.finish(id);
}

Future<void> _initBackgroundFetch() async {
  try {
    await BackgroundFetch.configure(
      BackgroundFetchConfig(
        minimumFetchInterval: 15,
        stopOnTerminate: false,
        enableHeadless: true,
        requiredNetworkType: NetworkType.ANY,
      ),
      (String id) async {
        try {
          await AppState.i.backgroundCheck();
        } catch (_) {}
        BackgroundFetch.finish(id);
      },
      (String id) async => BackgroundFetch.finish(id),
    );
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
  runApp(const WakeelApp());
  _initBackgroundFetch();
  BackgroundFetch.registerHeadlessTask(backgroundFetchHeadless);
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
            theme: AppTheme.light,
            darkTheme: AppTheme.dark,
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

import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_localizations/flutter_localizations.dart';
import 'package:intl/date_symbol_data_local.dart';

import 'core/i18n.dart';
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
  // بدل الشاشة الرمادية الصامتة (Release): اعرض نص الخطأ ليمكن تشخيصه.
  ErrorWidget.builder = (details) => Material(
        color: const Color(0xFFFFF4F4),
        child: Padding(
          padding: const EdgeInsets.all(12),
          child: SingleChildScrollView(
            child: SelectableText(
              'تعذّر عرض هذا الجزء:\n${details.exceptionAsString()}',
              textDirection: TextDirection.ltr,
              style: const TextStyle(fontSize: 12, color: Color(0xFF8A1C1C)),
            ),
          ),
        ),
      );
  runApp(const WakeelApp());
}

/// شريط ثابت: البيانات من المخبأ المشفّر والكتابة موقوفة حتى عودة السيرفر.
class _StaleBanner extends StatelessWidget {
  const _StaleBanner();

  @override
  Widget build(BuildContext context) {
    final at = AppState.i.centralFetchedAt?.add(const Duration(hours: 3));
    final when = at == null
        ? ''
        : ' — ${Tr.t('آخر تحديث')} ${at.year}-${at.month.toString().padLeft(2, '0')}-${at.day.toString().padLeft(2, '0')} '
            '${at.hour.toString().padLeft(2, '0')}:${at.minute.toString().padLeft(2, '0')}';
    return Directionality(
      textDirection: Tr.isEnglish ? TextDirection.ltr : TextDirection.rtl,
      child: Material(
        color: const Color(0xFFB45309),
        child: SafeArea(
          bottom: false,
          child: Padding(
            padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 6),
            child: Text(
              '${Tr.t('السيرفر غير متاح: البيانات غير محدثة والعمليات المالية موقوفة')}$when',
              textAlign: TextAlign.center,
              style: const TextStyle(
                  color: Colors.white,
                  fontSize: 12.5,
                  fontWeight: FontWeight.w800),
            ),
          ),
        ),
      ),
    );
  }
}

class WakeelApp extends StatelessWidget {
  const WakeelApp({super.key});
  @override
  Widget build(BuildContext context) => ListenableBuilder(
        listenable: AppState.i,
        builder: (context, _) {
          final isDark = AppState.i.settings['themeMode'] == 'dark';
          // التبديل مباشر: اللغة من تفضيلات الجهاز، والاتجاه يتبع اللغة.
          Tr.lang = AppState.i.settings['language'] == 'en' ? 'en' : 'ar';
          return MaterialApp(
            title: 'إدارة المشتركين',
            debugShowCheckedModeBanner: false,
            theme: AppTheme.lightFor(AppState.i.settings['themeAccent'],
                id: AppState.i.settings['themeName'] ?? 'midnight'),
            darkTheme: AppTheme.darkFor(AppState.i.settings['themeName'],
                AppState.i.settings['themeAccent']),
            themeMode: isDark ? ThemeMode.dark : ThemeMode.light,
            locale: Locale(Tr.lang),
            supportedLocales: const [Locale('ar'), Locale('en')],
            localizationsDelegates: const [
              GlobalMaterialLocalizations.delegate,
              GlobalWidgetsLocalizations.delegate,
              GlobalCupertinoLocalizations.delegate,
            ],
            builder: (context, child) => Column(children: [
              if (AppState.i.centralMode && AppState.i.centralStale)
                const _StaleBanner(),
              Expanded(child: child ?? const SizedBox.shrink()),
            ]),
            home: const AuthGate(),
          );
        },
      );
}

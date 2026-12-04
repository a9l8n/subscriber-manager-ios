import 'package:app_badge_plus/app_badge_plus.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter_local_notifications/flutter_local_notifications.dart';
import 'package:timezone/data/latest.dart' as tzdata;
import 'package:timezone/timezone.dart' as tz;

/// إشعارات محلية: تنبيه قبل انتهاء الاشتراك (بدون خادم، تُجدول على الجهاز).
class NotificationService {
  NotificationService._();
  static final NotificationService i = NotificationService._();

  final _plugin = FlutterLocalNotificationsPlugin();
  bool _ready = false;

  /// يُستدعى عند الضغط على أي إشعار؛ المزامنة تربط نفسها هنا.
  static void Function(String? payload)? onPayload;
  final Set<String> _seenActive = {};

  /// حمولة الإشعار الذي فتح التطبيق من الإغلاق التام (تُؤخذ مرة واحدة).
  static String? _launchPayload;
  static String? takeLaunchPayload() {
    final p = _launchPayload;
    _launchPayload = null;
    return p;
  }

  Future<void> init() async {
    if (_ready) return;
    tzdata.initializeTimeZones();
    tz.setLocalLocation(tz.getLocation('Asia/Baghdad'));
    await _plugin.initialize(const InitializationSettings(
      windows: WindowsInitializationSettings(
        appName: 'MILANO Smart Control',
        appUserModelId: 'Milano.SmartControl.Desktop',
        guid: '8b226c90-04eb-4f78-8e11-edca32e1dd04',
      ),
      android: AndroidInitializationSettings('@mipmap/ic_launcher'),
      iOS: DarwinInitializationSettings(
        requestAlertPermission: false,
        requestBadgePermission: false,
        requestSoundPermission: false,
      ),
    ), onDidReceiveNotificationResponse: (r) => onPayload?.call(r.payload));
    try {
      final d = await _plugin.getNotificationAppLaunchDetails();
      if (d?.didNotificationLaunchApp == true) {
        _launchPayload = d!.notificationResponse?.payload;
      }
    } catch (_) {}
    // قنوات أندرويد بصوت صريح (القناة لا تتغير بعد إنشائها، لذا معرّف جديد)
    final android = _plugin.resolvePlatformSpecificImplementation<
        AndroidFlutterLocalNotificationsPlugin>();
    await android?.createNotificationChannel(const AndroidNotificationChannel(
      'alerts_v3',
      'تنبيهات التطبيق',
      description: 'تذاكر الصيانة وأعطال الفات وتنبيهات مهمة',
      importance: Importance.max,
      playSound: true,
      sound: RawResourceAndroidNotificationSound('wakeel_alert'),
      enableVibration: true,
    ));
    _ready = true;
  }

  /// حمولات الإشعارات التي وصلت ولم تُعالَج بعد (تُقرأ عند العودة للتطبيق).
  Future<Set<String>> newDeliveredPayloads() async {
    try {
      await init();
      final list = await _plugin.getActiveNotifications();
      final out = <String>{};
      for (final n in list) {
        final p = n.payload;
        if (p == null || !p.startsWith('sync:')) continue;
        if (_seenActive.add('${n.id}|$p')) out.add(p);
      }
      return out;
    } catch (_) {
      return {};
    }
  }

  Future<bool> requestPermission() async {
    await init();
    final android = _plugin
        .resolvePlatformSpecificImplementation<
            AndroidFlutterLocalNotificationsPlugin>();
    final a = await android?.requestNotificationsPermission();
    final ios = _plugin.resolvePlatformSpecificImplementation<
        IOSFlutterLocalNotificationsPlugin>();
    final b = await ios?.requestPermissions(alert: true, badge: true, sound: true);
    return (a ?? b ?? true);
  }

  static const _details = NotificationDetails(
    android: AndroidNotificationDetails(
      'expiry',
      'تنبيهات الانتهاء',
      channelDescription: 'تنبيه قبل انتهاء اشتراك المشتركين',
      importance: Importance.high,
      priority: Priority.high,
      playSound: true,
      enableVibration: true,
    ),
    iOS: DarwinNotificationDetails(presentAlert: true, presentSound: true),
  );

  /// يعيد جدولة التنبيهات: كل مشترك ينتهي اشتراكه يصله تنبيه قبل يوم الساعة 9 صباحاً،
  /// وآخر تنبيه يوم الانتهاء نفسه. (آيفون يسمح بـ 64 تنبيه معلّق كحد أقصى.)
  Future<void> scheduleExpiry(List<({String name, DateTime end})> subs,
      {int leadDays = 1}) async {
    // Inno Setup has no MSIX identity. Avoid stale reminders that Windows
    // may be unable to remove when subscriber or financial data changes.
    if (defaultTargetPlatform == TargetPlatform.windows) return;
    await init();
    // نلغي المجدولة فقط (لا cancelAll) حتى لا تُمسح إشعارات وصلت فعلاً
    // مثل «تفعيل خارجي» وعطل الفات والتذاكر قبل أن تقرأها.
    for (final r in await _plugin.pendingNotificationRequests()) {
      await _plugin.cancel(r.id);
    }
    final now = tz.TZDateTime.now(tz.local);
    final upcoming = <({String name, tz.TZDateTime at, bool today})>[];
    for (final s in subs) {
      final day = tz.TZDateTime(tz.local, s.end.year, s.end.month, s.end.day, 9);
      final before = day.subtract(Duration(days: leadDays));
      if (before.isAfter(now)) {
        upcoming.add((name: s.name, at: before, today: false));
      } else if (day.isAfter(now)) {
        upcoming.add((name: s.name, at: day, today: true));
      }
    }
    upcoming.sort((a, b) => a.at.compareTo(b.at));
    var id = 1;
    for (final u in upcoming.take(30)) {
      await _plugin.zonedSchedule(
        id++,
        u.today ? 'ينتهي اشتراكه اليوم' : 'ينتهي اشتراكه غداً',
        u.name,
        u.at,
        _details,
        payload: 'sync:portal',
        androidScheduleMode: AndroidScheduleMode.inexactAllowWhileIdle,

      );
    }
  }

  /// ملخص صباحي (الساعة 8:30) للأيام السبعة القادمة: كم اشتراكاً ينتهي ذلك اليوم.
  /// يجب استدعاؤه بعد [scheduleExpiry] لأن الأخير يمسح كل التنبيهات.
  /// إشعار فوري (تنبيه عطل فات).
  Future<void> showNow(int id, String title, String body,
      {String payload = 'sync:portal'}) async {
    await init();
    await _plugin.show(
      id,
      title,
      body,
      const NotificationDetails(
        android: AndroidNotificationDetails(
          'alerts_v3',
          'تنبيهات التطبيق',
          channelDescription: 'تذاكر الصيانة وأعطال الفات وتنبيهات مهمة',
          importance: Importance.max,
          priority: Priority.high,
          playSound: true,
          sound: RawResourceAndroidNotificationSound('wakeel_alert'),
          enableVibration: true,
        ),
        iOS: DarwinNotificationDetails(
            presentAlert: true, presentSound: true, presentBadge: true),
      ),
      payload: payload,
    );
  }

  Future<void> scheduleDigest(List<DateTime> ends) async {
    // Inno Setup has no MSIX identity. Avoid stale reminders that Windows
    // may be unable to remove when subscriber or financial data changes.
    if (defaultTargetPlatform == TargetPlatform.windows) return;
    await init();
    final now = tz.TZDateTime.now(tz.local);
    for (var i = 0; i < 7; i++) {
      final day = DateTime(now.year, now.month, now.day).add(Duration(days: i));
      final at = tz.TZDateTime(tz.local, day.year, day.month, day.day, 8, 30);
      if (!at.isAfter(now)) continue;
      final n = ends
          .where((e) =>
              e.year == day.year && e.month == day.month && e.day == day.day)
          .length;
      if (n == 0) continue;
      await _plugin.zonedSchedule(
        100 + i,
        'ملخص اليوم',
        'ينتهي اليوم $n اشتراك — افتح التطبيق وذكّرهم بالواتساب',
        at,
        _details,
        payload: 'sync:portal',
        androidScheduleMode: AndroidScheduleMode.inexactAllowWhileIdle,

      );
    }
  }

  /// رقم صغير على أيقونة التطبيق الخارجية (آيفون وأندرويد). 0 يمسحه.
  Future<void> setBadge(int count) async {
    if (defaultTargetPlatform != TargetPlatform.iOS &&
        defaultTargetPlatform != TargetPlatform.android) {
      return;
    }
    try {
      await AppBadgePlus.updateBadge(count < 0 ? 0 : count);
    } catch (_) {}
  }

  /// تذكير يوم 18 من كل شهر (الساعة 10 صباحاً): سجّل راجع الشركة.
  Future<void> scheduleRebateReminder() async {
    // Inno Setup has no MSIX identity. Avoid stale reminders that Windows
    // may be unable to remove when subscriber or financial data changes.
    if (defaultTargetPlatform == TargetPlatform.windows) return;
    await init();
    final now = tz.TZDateTime.now(tz.local);
    var at = tz.TZDateTime(tz.local, now.year, now.month, 18, 10);
    if (!at.isAfter(now)) at = tz.TZDateTime(tz.local, now.year, now.month + 1, 18, 10);
    await _plugin.zonedSchedule(
      300,
      'راجع الشركة',
      'نزل راجع الشهر؟ سجّله وقارنه بعدد المفعّلين',
      at,
      _details,
      payload: 'sync:portal',
        androidScheduleMode: AndroidScheduleMode.inexactAllowWhileIdle,

      matchDateTimeComponents: DateTimeComponents.dayOfMonthAndTime,
    );
  }

  /// تنبيه مرور مدة الدين (7/10/15 يوم) — الساعة 10 صباحاً
  Future<void> scheduleDebtOverdue(
      List<({String name, DateTime day})> list, int days) async {
    // Inno Setup has no MSIX identity. Avoid stale reminders that Windows
    // may be unable to remove when subscriber or financial data changes.
    if (defaultTargetPlatform == TargetPlatform.windows) return;
    await init();
    for (var k = 600; k < 612; k++) {
      await _plugin.cancel(k);
    }
    final now = tz.TZDateTime.now(tz.local);
    var id = 600;
    for (final p in list.take(12)) {
      final at = tz.TZDateTime(tz.local, p.day.year, p.day.month, p.day.day, 10);
      if (!at.isAfter(now)) continue;
      await _plugin.zonedSchedule(
        id++,
        'مرّ على دينه $days أيام',
        p.name,
        at,
        _details,
        payload: 'sync:portal',
        androidScheduleMode: AndroidScheduleMode.inexactAllowWhileIdle,

      );
    }
  }

  /// تذكير يوم وعد التسديد (الساعة 10 صباحاً).
  Future<void> scheduleDebtPromises(
      List<({String name, DateTime day})> list) async {
    // Inno Setup has no MSIX identity. Avoid stale reminders that Windows
    // may be unable to remove when subscriber or financial data changes.
    if (defaultTargetPlatform == TargetPlatform.windows) return;
    await init();
    for (var k = 400; k < 412; k++) {
      await _plugin.cancel(k);
    }
    final now = tz.TZDateTime.now(tz.local);
    var id = 400;
    for (final p in list.take(12)) {
      final at = tz.TZDateTime(tz.local, p.day.year, p.day.month, p.day.day, 10);
      if (!at.isAfter(now)) continue;
      await _plugin.zonedSchedule(
        id++,
        'حان وعد التسديد',
        p.name,
        at,
        _details,
        payload: 'sync:portal',
        androidScheduleMode: AndroidScheduleMode.inexactAllowWhileIdle,

      );
    }
  }

  Future<void> cancelAll() async {
    await init();
    await _plugin.cancelAll();
  }
}

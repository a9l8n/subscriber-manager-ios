import 'package:flutter_local_notifications/flutter_local_notifications.dart';
import 'package:timezone/data/latest.dart' as tzdata;
import 'package:timezone/timezone.dart' as tz;

/// إشعارات محلية: تنبيه قبل انتهاء الاشتراك (بدون خادم، تُجدول على الجهاز).
class NotificationService {
  NotificationService._();
  static final NotificationService i = NotificationService._();

  final _plugin = FlutterLocalNotificationsPlugin();
  bool _ready = false;

  Future<void> init() async {
    if (_ready) return;
    tzdata.initializeTimeZones();
    tz.setLocalLocation(tz.getLocation('Asia/Baghdad'));
    await _plugin.initialize(const InitializationSettings(
      android: AndroidInitializationSettings('@mipmap/ic_launcher'),
      iOS: DarwinInitializationSettings(
        requestAlertPermission: false,
        requestBadgePermission: false,
        requestSoundPermission: false,
      ),
    ));
    _ready = true;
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
    ),
    iOS: DarwinNotificationDetails(presentAlert: true, presentSound: true),
  );

  /// يعيد جدولة التنبيهات: كل مشترك ينتهي اشتراكه يصله تنبيه قبل يوم الساعة 9 صباحاً،
  /// وآخر تنبيه يوم الانتهاء نفسه. (آيفون يسمح بـ 64 تنبيه معلّق كحد أقصى.)
  Future<void> scheduleExpiry(List<({String name, DateTime end})> subs,
      {int leadDays = 1}) async {
    await init();
    await _plugin.cancelAll();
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
    for (final u in upcoming.take(55)) {
      await _plugin.zonedSchedule(
        id++,
        u.today ? 'ينتهي اشتراكه اليوم' : 'ينتهي اشتراكه غداً',
        u.name,
        u.at,
        _details,
        androidScheduleMode: AndroidScheduleMode.inexactAllowWhileIdle,
        uiLocalNotificationDateInterpretation:
            UILocalNotificationDateInterpretation.absoluteTime,
      );
    }
  }

  Future<void> cancelAll() async {
    await init();
    await _plugin.cancelAll();
  }
}

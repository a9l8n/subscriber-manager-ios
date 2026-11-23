import 'dart:io' show Platform;

import 'package:flutter/foundation.dart' show kIsWeb;
import 'package:flutter_local_notifications/flutter_local_notifications.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:timezone/data/latest_all.dart' as tz_data;
import 'package:timezone/timezone.dart' as tz;

/// Local reminders for the agent. Nothing here sends messages to subscribers.
class LocalNotifications {
  LocalNotifications._();
  static final LocalNotifications instance = LocalNotifications._();

  static const _idsKey = 'agentPortal.scheduledNotificationIds.v1';
  static const _channelId = 'subscriber_manager_reminders';
  final FlutterLocalNotificationsPlugin _plugin =
      FlutterLocalNotificationsPlugin();
  bool _initialized = false;

  Future<void> initialize() async {
    if (_initialized || kIsWeb) return;
    tz_data.initializeTimeZones();
    try {
      tz.setLocalLocation(tz.getLocation('Asia/Baghdad'));
    } catch (_) {
      tz.setLocalLocation(tz.UTC);
    }
    const settings = InitializationSettings(
      android: AndroidInitializationSettings('ic_stat_notify'),
      iOS: DarwinInitializationSettings(
        requestAlertPermission: false,
        requestBadgePermission: false,
        requestSoundPermission: false,
      ),
    );
    await _plugin.initialize(settings: settings);
    _initialized = true;
  }

  Future<bool> requestPermission() async {
    await initialize();
    if (kIsWeb) return false;
    if (Platform.isAndroid) {
      return await _plugin
              .resolvePlatformSpecificImplementation<
                AndroidFlutterLocalNotificationsPlugin
              >()
              ?.requestNotificationsPermission() ??
          false;
    }
    if (Platform.isIOS) {
      return await _plugin
              .resolvePlatformSpecificImplementation<
                IOSFlutterLocalNotificationsPlugin
              >()
              ?.requestPermissions(alert: true, badge: true, sound: true) ??
          false;
    }
    return false;
  }

  Future<void> showTestNotification() async {
    await initialize();
    await _plugin.show(
      id: 1,
      title: 'إدارة المشتركين',
      body: 'الإشعارات تعمل على هذا الجهاز.',
      notificationDetails: _details,
    );
  }

  Future<void> showActivity(String title, String body) async {
    await initialize();
    final id = DateTime.now().millisecondsSinceEpoch.remainder(2000000000) + 2;
    await _plugin.show(
      id: id,
      title: title,
      body: body,
      notificationDetails: _details,
    );
  }

  Future<void> sync({
    required Map<String, dynamic> settings,
    required List<Map<String, dynamic>> customers,
    required double totalDebt,
    required int debtorsCount,
    required String totalDebtLabel,
  }) async {
    await initialize();
    if (kIsWeb) return;
    final prefs = await SharedPreferences.getInstance();
    final previousIds = prefs.getStringList(_idsKey) ?? const <String>[];
    for (final rawId in previousIds) {
      final id = int.tryParse(rawId);
      if (id != null) await _plugin.cancel(id: id);
    }
    await prefs.remove(_idsKey);

    if (settings['notificationsEnabled'] != true) return;

    final plan = <_PlannedNotification>[];
    final now = DateTime.now();
    if (settings['notifyExpiringSoon'] != false) {
      final byExpiryDate = <DateTime, List<String>>{};
      for (final customer in customers) {
        final expiry = _parseDate(customer['renewalDate']);
        if (expiry == null) continue;
        final date = DateTime(expiry.year, expiry.month, expiry.day);
        final daysLeft = date
            .difference(DateTime(now.year, now.month, now.day))
            .inDays;
        if (daysLeft < 0 || daysLeft > 14) continue;
        final status = '${customer['status'] ?? ''}'.toLowerCase();
        if (status == 'expired' || status == 'منتهي') continue;
        byExpiryDate
            .putIfAbsent(date, () => <String>[])
            .add('${customer['name'] ?? 'مشترك'}'.trim());
      }
      for (final entry in byExpiryDate.entries) {
        final noticeAt = entry.key.subtract(const Duration(days: 1));
        final scheduled = DateTime(
          noticeAt.year,
          noticeAt.month,
          noticeAt.day,
          9,
        );
        if (!scheduled.isAfter(now)) continue;
        final names = entry.value
            .where((name) => name.isNotEmpty)
            .take(3)
            .join('، ');
        final others = entry.value.length > 3
            ? ' وآخرين (${entry.value.length - 3})'
            : '';
        plan.add(
          _PlannedNotification(
            id: _dateId(entry.key),
            title: 'اشتراكات تنتهي قريبًا',
            body: '${entry.value.length} اشتراك: $names$others',
            at: scheduled,
          ),
        );
      }
    }

    if (settings['notifyDailyDebt'] != false && totalDebt > 0) {
      if (debtorsCount > 0) {
        final at = _nextNineAm(now);
        plan.add(
          _PlannedNotification(
            id: 10,
            title: 'متابعة الديون',
            body: 'عندك $debtorsCount مشترك عليهم دين بمبلغ $totalDebtLabel',
            at: at,
          ),
        );
      }
    }

    final wallet = _asDouble(settings['portalWalletBalance']);
    final threshold = _asDouble(settings['notificationLowBalanceThreshold']);
    if (settings['notifyLowAgentBalance'] != false &&
        wallet > 0 &&
        threshold > 0 &&
        wallet <= threshold) {
      plan.add(
        _PlannedNotification(
          id: 11,
          title: 'رصيد الوكيل منخفض',
          body: 'الرصيد الحالي ${_formatAmount(wallet)} د.ع',
          at: _nextNineAm(now),
        ),
      );
    }

    for (final item in plan) {
      await _plugin.zonedSchedule(
        id: item.id,
        title: item.title,
        body: item.body,
        scheduledDate: tz.TZDateTime.from(item.at, tz.local),
        notificationDetails: _details,
        androidScheduleMode: AndroidScheduleMode.inexactAllowWhileIdle,
      );
    }
    if (plan.isNotEmpty) {
      await prefs.setStringList(
        _idsKey,
        plan.map((item) => '${item.id}').toList(),
      );
    }
  }

  NotificationDetails get _details => const NotificationDetails(
    android: AndroidNotificationDetails(
      _channelId,
      'تذكيرات المشتركين',
      channelDescription: 'تنبيهات الاشتراكات والديون ورصيد الوكيل',
      importance: Importance.high,
      priority: Priority.high,
      category: AndroidNotificationCategory.reminder,
    ),
    iOS: DarwinNotificationDetails(presentAlert: true, presentSound: true),
  );

  static DateTime? _parseDate(Object? value) {
    var raw = '$value'.trim();
    const arabicDigits = '٠١٢٣٤٥٦٧٨٩';
    for (var i = 0; i < arabicDigits.length; i++) {
      raw = raw.replaceAll(arabicDigits[i], '$i');
    }
    return DateTime.tryParse(raw);
  }

  static double _asDouble(Object? value) =>
      value is num ? value.toDouble() : double.tryParse('$value') ?? 0;

  static int _dateId(DateTime date) =>
      1000 + date.year * 10000 + date.month * 100 + date.day;

  static DateTime _nextNineAm(DateTime now) {
    var next = DateTime(now.year, now.month, now.day, 9);
    if (!next.isAfter(now)) next = next.add(const Duration(days: 1));
    return next;
  }

  static String _formatAmount(double amount) => amount
      .round()
      .toString()
      .replaceAllMapped(RegExp(r'\B(?=(\d{3})+(?!\d))'), (_) => ',');
}

class _PlannedNotification {
  const _PlannedNotification({
    required this.id,
    required this.title,
    required this.body,
    required this.at,
  });

  final int id;
  final String title;
  final String body;
  final DateTime at;
}

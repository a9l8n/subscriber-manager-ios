import 'dart:async';

import 'package:sqflite/sqflite.dart';

import '../data/operations/external_activation_service.dart';
import 'clock.dart';
import 'portal_sync.dart';
import 'push/push_service.dart';
import 'reminder_generator.dart';

/// دورة خلفية على السيرفر الرئيسي: مزامنة البوابة (إن هُيئت)، ثم اكتشاف التفعيل
/// الخارجي، ثم رفع أحداث الإشعارات وإرسالها. لا تكتب أي أثر مالي.
class BackgroundMonitor {
  BackgroundMonitor({
    required this.db,
    required this.clock,
    required this.push,
    this.portal,
    this.reminders,
    this.interval = const Duration(minutes: 1),
    this.primary = true,
    this.mayWrite,
  });

  final Database db;
  final Clock clock;
  final PushService push;
  final PortalSync? portal;
  final ReminderGenerator? reminders;

  /// نتيجة آخر مزامنة فعلية (غير المتجاوزة بسبب الفاصل الزمني).
  PortalSyncResult? lastSync;
  final Duration interval;
  final bool primary;
  final Future<bool> Function()? mayWrite;

  Timer? _timer;
  Future<void>? _running;

  /// نوع آخر خطأ فقط، بلا بيانات.
  String? lastError;

  void start() {
    _timer ??= Timer.periodic(interval, (_) => unawaited(tick()));
  }

  Future<void> stop() async {
    _timer?.cancel();
    _timer = null;
    await _running;
  }

  /// دورة واحدة. تتجاهل الاستدعاء المتداخل.
  Future<void> tick() => _running ??= _tick().whenComplete(() {
        _running = null;
      });

  Future<void> _tick() async {
    if (!primary) return;
    final gate = mayWrite;
    if (gate != null && !await gate()) return;
    lastError = null;
    // كل خطوة مستقلة: فشل إحداها لا يمنع الباقي.
    for (final step in <Future<Object?> Function()>[
      () async {
        final result = await portal?.run();
        if (result != null && result != PortalSyncResult.throttled) {
          lastSync = result;
        }
        return result;
      },
      () => ExternalActivationService(db: db, now: clock).detectFromPortal(),
      () async => reminders?.run(),
      push.collect,
      push.deliver,
    ]) {
      try {
        await step();
      } catch (error) {
        lastError = error.runtimeType.toString();
      }
    }
  }
}

import 'dart:async';

import 'package:sqflite/sqflite.dart';

import '../data/backup/backup_queue.dart';
import '../data/operations/external_activation_service.dart';
import 'clock.dart';
import 'portal_sync.dart';
import 'push/push_service.dart';
import 'reminder_generator.dart';
import 'server_backups.dart';

/// دورة خلفية على السيرفر الرئيسي: مزامنة البوابة (إن هُيئت)، ثم اكتشاف التفعيل
/// الخارجي، ثم النسخة اليومية، ثم رفع أحداث الإشعارات وإرسالها. لا تكتب أي أثر
/// مالي.
class BackgroundMonitor {
  BackgroundMonitor({
    required this.db,
    required this.clock,
    required this.push,
    this.portal,
    this.reminders,
    this.backups,
    this.cloud,
    this.cloudRetryAfter = const Duration(minutes: 15),
    this.interval = const Duration(minutes: 1),
    this.primary = true,
    this.mayWrite,
  });

  final Database db;
  final Clock clock;
  final PushService push;
  final PortalSync? portal;
  final ReminderGenerator? reminders;
  final AutoBackup? backups;

  /// رفع النسخ المشفّرة خارج الحاسبة؛ null = لا اعتماد، فلا رفع.
  final CloudBackupProvider? cloud;
  final Duration cloudRetryAfter;
  DateTime? _cloudFailedAt;

  /// نتيجة آخر مزامنة فعلية (غير المتجاوزة بسبب الفاصل الزمني).
  PortalSyncResult? lastSync;
  final Duration interval;
  final bool primary;
  final Future<bool> Function()? mayWrite;

  Timer? _timer;
  String? _startedAt;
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

  /// إشعار واحد لكل تشغيل، وواحد باليوم لكل سبب تعذّر مزامنة البوابة.
  Future<void> _serverStatus() async {
    final stamp = clock().toUtc().toIso8601String();
    final started = _startedAt ??= stamp;
    await push.raise(PushCategory.serverStatus, 'server:start:$started');
    final sync = lastSync;
    if (sync != null &&
        sync != PortalSyncResult.synced &&
        sync != PortalSyncResult.notBound) {
      await push.raise(PushCategory.serverStatus,
          'portal:${sync.name}:${stamp.substring(0, 10)}');
    }
  }

  /// نجاح النسخة إشعار لكل نسخة، وفشلها إشعار واحد باليوم.
  Future<void> _autoBackup() async {
    final result = await backups?.run();
    if (result == AutoBackupResult.created) {
      await push.raise(
          PushCategory.backupResult, 'backup:${backups!.lastBackupId}:created',
          ref: backups!.lastBackupId);
    } else if (result == AutoBackupResult.failed) {
      final day = clock().toUtc().toIso8601String().substring(0, 10);
      await push.raise(PushCategory.backupResult, 'backup:auto-failed:$day');
    }
  }

  /// نسخة واحدة لكل دورة، ومهلة بعد الفشل حتى لا يُطرق المزوّد كل دقيقة.
  Future<void> _upload() async {
    final provider = cloud;
    if (provider == null) return;
    final failed = _cloudFailedAt;
    if (failed != null && clock().difference(failed) < cloudRetryAfter) return;
    try {
      await BackupQueueService(db: db, now: clock).processNext(provider);
      _cloudFailedAt = null;
    } catch (_) {
      _cloudFailedAt = clock();
      final day = clock().toUtc().toIso8601String().substring(0, 10);
      await push.raise(PushCategory.backupResult, 'backup:upload-failed:$day');
      rethrow;
    }
  }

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
      _serverStatus,
      () => ExternalActivationService(db: db, now: clock).detectFromPortal(),
      () async => reminders?.run(),
      _autoBackup,
      _upload,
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

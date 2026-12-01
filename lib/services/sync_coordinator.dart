import 'dart:async';

import 'package:flutter/widgets.dart';

import 'app_state.dart';
import 'notification_service.dart';

/// مزامنة تكيفية تعتمد على الإشعارات (Notification-Driven Adaptive Sync).
///
/// - البيانات المحلية تظهر فوراً، والتحديث يجري بصمت في الخلفية.
/// - الإشعار (ضغطة عليه أو وصوله أثناء غياب التطبيق) يحفّز مزامنة المجال المرتبط به فقط.
/// - مؤقت دوري احتياطي يبطؤ تدريجياً كلما لم يتغيّر شيء، ويسرّع عند ظهور تغيير.
/// - يتوقف المؤقت كلياً عند ذهاب التطبيق للخلفية (iOS يتكفل بـ BGAppRefresh الحالي).
/// - الطلبات المتزامنة تُدمج (AppState.refresh وفحوصات الفات والتذاكر).
class SyncCoordinator with WidgetsBindingObserver {
  SyncCoordinator._();
  static final SyncCoordinator i = SyncCoordinator._();

  static const _steps = [3, 5, 8, 12]; // دقائق
  static const _staleOnResume = Duration(minutes: 2);
  static const _minGap = Duration(seconds: 45);

  Timer? _timer;
  bool _started = false;
  bool _foreground = true;
  int _quiet = 0;

  /// الصفحة التي يستخدمها المستخدم الآن: تحدد ما يُحدَّث أولاً.
  String _focus = 'portal';
  String get focus => _focus;
  void setFocus(String value) {
    if (_focus == value) return;
    _focus = value;
    if (value == 'tickets') unawaited(AppState.i.syncTickets());
    _schedule();
  }

  void start() {
    if (_started) return;
    _started = true;
    _foreground = true;
    WidgetsBinding.instance.addObserver(this);
    NotificationService.onPayload = onNotificationPayload;
    _schedule();
  }

  void stop() {
    if (!_started) return;
    _started = false;
    _timer?.cancel();
    _timer = null;
    WidgetsBinding.instance.removeObserver(this);
    if (NotificationService.onPayload == onNotificationPayload) {
      NotificationService.onPayload = null;
    }
  }

  Duration get _interval {
    final base = _steps[_quiet.clamp(0, _steps.length - 1)];
    // الصفحة النشطة لها أولوية: التذاكر أسرع، وغيرها حسب التكيّف.
    final minutes = _focus == 'tickets' ? (base > 3 ? 3 : base) : base;
    return Duration(minutes: minutes);
  }

  void _schedule() {
    _timer?.cancel();
    if (!_started || !_foreground) return;
    _timer = Timer(_interval, _tick);
  }

  Future<void> _tick() async {
    await syncPortal();
    if (_focus == 'tickets') await AppState.i.syncTickets();
    _schedule();
  }

  /// مزامنة بيانات البوابة (صامتة). [force] يتجاوز فاصل الحماية من التكرار.
  Future<void> syncPortal({bool force = false}) async {
    final s = AppState.i;
    if (s.partnerId == null) return;
    final last = s.lastRefreshAt;
    if (!force && last != null && DateTime.now().difference(last) < _minGap) {
      return;
    }
    final before = s.portalVersion;
    await s.refresh(silent: true);
    final changed = s.portalVersion != before;
    _quiet = changed ? 0 : (_quiet + 1).clamp(0, _steps.length - 1);
  }

  /// حمولة إشعار: نزامن المجال المرتبط فقط.
  void onNotificationPayload(String? payload) {
    if (payload == null || !payload.startsWith('sync:')) return;
    _quiet = 0;
    switch (payload.substring(5)) {
      case 'tickets':
        unawaited(AppState.i.syncTickets(force: true));
      case 'fats':
        unawaited(() async {
          await syncPortal(force: true);
          await AppState.i.syncFats(force: true);
        }());
      default:
        unawaited(syncPortal(force: true));
    }
    _schedule();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.resumed) {
      _foreground = true;
      final last = AppState.i.lastRefreshAt;
      if (last == null || DateTime.now().difference(last) > _staleOnResume) {
        unawaited(syncPortal(force: true));
      }
      unawaited(_handleDelivered());
      _schedule();
    } else if (state == AppLifecycleState.paused) {
      _foreground = false;
      _timer?.cancel();
      _timer = null;
    }
  }

  /// إشعارات وصلت وأنت خارج التطبيق: نحدّث مجالاتها عند العودة.
  Future<void> _handleDelivered() async {
    final payloads = await NotificationService.i.newDeliveredPayloads();
    for (final p in payloads) {
      onNotificationPayload(p);
    }
  }
}

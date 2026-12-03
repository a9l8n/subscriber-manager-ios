import 'dart:async';

import 'dart:io';

import 'package:connectivity_plus/connectivity_plus.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/widgets.dart';

import 'app_state.dart';
import 'ftth_api.dart';
import 'notification_center.dart';
import 'notification_service.dart';

/// مزامنة تكيفية تعتمد على الإشعارات (Notification-Driven Adaptive Sync).
///
/// - البيانات المحلية تظهر فوراً، والتحديث يجري بصمت في الخلفية.
/// - الإشعار (ضغطة عليه أو وصوله أثناء غياب التطبيق) يحفّز مزامنة المجال المرتبط به فقط.
/// - مؤقت دوري احتياطي يبطؤ تدريجياً كلما لم يتغيّر شيء، ويسرّع عند ظهور تغيير.
/// - يتوقف المؤقت كلياً عند ذهاب التطبيق للخلفية (iOS يتكفل بـ BGAppRefresh الحالي).
/// - الطلبات المتزامنة تُدمج (AppState.refresh وفحوصات الفات والتذاكر).
/// ما يحتاجه المنسّق من حالة التطبيق (يسمح بمحاكاتها بالاختبارات بلا شبكة حقيقية).
abstract class SyncPort {
  String? get partnerId;
  DateTime? get lastRefreshAt;
  int get portalVersion;
  bool get lastSyncFailed;
  Future<void> refresh({bool silent = false});
  Future<void> syncTickets({bool force = false});
  Future<void> syncFats({bool force = false});
}

/// منفّذ المزامنة الحقيقي. يقبل نسخة AppState (الافتراضي: المفردة) ليسمح باختبارات التكامل.
class AppStateSyncPort implements SyncPort {
  AppStateSyncPort([AppState? s]) : _s = s;
  final AppState? _s;
  AppState get _a => _s ?? AppState.i;
  @override
  String? get partnerId => _a.partnerId;
  @override
  DateTime? get lastRefreshAt => _a.lastRefreshAt;
  @override
  int get portalVersion => _a.portalVersion;
  @override
  bool get lastSyncFailed => _a.lastSyncFailed;
  @override
  Future<void> refresh({bool silent = false}) =>
      _a.refresh(silent: silent);
  @override
  Future<void> syncTickets({bool force = false}) =>
      _a.syncTickets(force: force);
  @override
  Future<void> syncFats({bool force = false}) =>
      _a.syncFats(force: force);
}

Stream<List<ConnectivityResult>> _realConnectivity() =>
    Connectivity().onConnectivityChanged;

class SyncCoordinator with WidgetsBindingObserver {
  SyncCoordinator._()
      : _p = AppStateSyncPort(),
        _now = DateTime.now,
        _connectivity = _realConnectivity,
        _delivered = _realDelivered;

  /// للاختبارات فقط: منسّق بمنفّذ وهمي وساعة وشبكة افتراضية.
  @visibleForTesting
  SyncCoordinator.forTest({
    required SyncPort port,
    required DateTime Function() now,
    required Stream<List<ConnectivityResult>> Function() connectivity,
    Future<Set<String>> Function()? delivered,
  })  : _p = port,
        _now = now,
        _connectivity = connectivity,
        _delivered = delivered ?? (() async => <String>{});

  static final SyncCoordinator i = SyncCoordinator._();

  final SyncPort _p;
  final DateTime Function() _now;
  final Stream<List<ConnectivityResult>> Function() _connectivity;
  final Future<Set<String>> Function() _delivered;

  static Future<Set<String>> _realDelivered() =>
      NotificationService.i.newDeliveredPayloads();

  @visibleForTesting
  int get quietStep => _quiet;
  @visibleForTesting
  Duration get currentInterval => _interval;

  static const _steps = [3, 5, 8, 12]; // دقائق
  // مدة صلاحية مختلفة لكل نوع بيانات (الرصيد وحالات الاشتراك أعلى أولوية)
  static const ttlPortal = Duration(seconds: 60); // اشتراكات + رصيد المحفظة
  static const ttlTickets = Duration(minutes: 3);
  static const ttlFats = Duration(minutes: 10);

  Timer? _timer;
  Timer? _reconnect;
  StreamSubscription<List<ConnectivityResult>>? _net;
  bool _wasOffline = false;
  bool _retrySoon = false;
  bool _started = false;
  bool _foreground = true;
  int _quiet = 0;
  int _diagHolds = 0;

  /// أثناء فحص الشبكة نؤجّل المزامنة الدورية/الاتصال/العودة حتى لا تتداخل مع القياس.
  /// الضغط على إشعار (نية المستخدم) والعمليات المالية لا تتأثر.
  bool get diagHeld => _diagHolds > 0;
  void holdForDiagnostics() => _diagHolds++;
  void releaseDiagnostics() {
    if (_diagHolds > 0) _diagHolds--;
    if (_diagHolds == 0 && _started && _foreground) {
      _schedule();
      // مزامنة واحدة إن كانت البيانات قديمة (يحترم TTL)
      unawaited(syncPortal());
      // مزامنة الباور تستأنف تلقائياً من مكان التوقف (المكتمل لا يتكرر: التقدم محفوظ)
      unawaited(AppState.i.syncRx());
    }
  }

  /// الصفحة التي يستخدمها المستخدم الآن: تحدد ما يُحدَّث أولاً.
  String _focus = 'portal';
  String get focus => _focus;
  void setFocus(String value) {
    if (_focus == value) return;
    _focus = value;
    if (value == 'tickets') unawaited(_p.syncTickets());
    _schedule();
  }

  void start() {
    if (_started) return;
    _started = true;
    _foreground = true;
    WidgetsBinding.instance.addObserver(this);
    NotificationService.onPayload = _tapHandler;
    _listenConnectivity();
    _schedule();
  }

  /// عند عودة الاتصال نزامن فوراً بدل انتظار المؤقت.
  void _listenConnectivity() {
    _net?.cancel();
    try {
      _net = _connectivity().listen((results) {
        final offline =
            results.isEmpty || results.every((r) => r == ConnectivityResult.none);
        if (offline) {
          _wasOffline = true;
          _reconnect?.cancel();
          _reconnect = null;
          return;
        }
        if (_wasOffline || _p.lastSyncFailed) {
          _wasOffline = false;
          SyncStats.reconnects++;
          _quiet = 0;
          _reconnect?.cancel();
          _reconnect = Timer(const Duration(seconds: 2), () {
            _reconnect = null;
            if (_started && _foreground && !diagHeld) {
              unawaited(syncPortal(force: true));
            }
          });
        }
      });
    } catch (_) {}
  }

  void stop() {
    if (!_started) return;
    _started = false;
    _timer?.cancel();
    _timer = null;
    _reconnect?.cancel();
    _reconnect = null;
    _net?.cancel();
    _net = null;
    WidgetsBinding.instance.removeObserver(this);
    if (NotificationService.onPayload == _tapHandler) {
      NotificationService.onPayload = null;
    }
  }

  Duration get _interval {
    final base = _steps[_quiet];
    // الصفحة النشطة لها أولوية: التذاكر أسرع، وغيرها حسب التكيّف.
    final minutes = _focus == 'tickets' ? (base > 3 ? 3 : base) : base;
    return Duration(minutes: minutes);
  }

  void _schedule() {
    _timer?.cancel();
    if (!_started || !_foreground) return;
    // بعد فشل مزامنة (شبكة ضعيفة) نعيد المحاولة بعد 30 ثانية مرة واحدة
    final wait = _retrySoon ? const Duration(seconds: 30) : _interval;
    _retrySoon = false;
    _timer = Timer(wait, _tick);
  }

  Future<void> _tick() async {
    if (diagHeld) {
      _schedule(); // نعيد الجدولة؛ يُنفَّذ بعد انتهاء الفحص
      return;
    }
    // الأولوية: الاشتراكات والرصيد، ثم باقي المجالات حسب صلاحيتها
    await syncPortal();
    if (_focus == 'tickets') {
      await _p.syncTickets();
    } else {
      await _p.syncTickets();
      await _p.syncFats();
    }
    _schedule();
  }

  /// مزامنة بيانات البوابة (صامتة). [force] يتجاوز فاصل الحماية من التكرار.
  Future<void> syncPortal({bool force = false}) async {
    final s = _p;
    if (s.partnerId == null) return;
    final last = s.lastRefreshAt;
    if (!force && last != null && _now().difference(last) < ttlPortal) {
      SyncStats.skipped++;
      return;
    }
    final before = s.portalVersion;
    final reqBefore = FtthApi.requests;
    final sw = Stopwatch()..start();
    await s.refresh(silent: true);
    sw.stop();
    final changed = s.portalVersion != before;
    SyncStats.record(sw.elapsedMilliseconds, FtthApi.requests - reqBefore,
        changed: changed, failed: s.lastSyncFailed);
    if (s.lastSyncFailed) {
      _retrySoon = true;
    } else {
      _quiet = changed ? 0 : (_quiet < _steps.length - 1 ? _quiet + 1 : _quiet);
    }
  }

  /// ضغط المستخدم على إشعار نظام: نزامن ونفتح الحدث نفسه (بلا تنفيذ أي إجراء).
  late final void Function(String?) _tapHandler =
      (p) => onNotificationPayload(p, tapped: true);

  /// حمولة إشعار: نزامن المجال المرتبط فقط. الفتح المباشر على الحدث يحصل فقط عند
  /// الضغط الفعلي [tapped] لا عند مجرد وصول الإشعار.
  void onNotificationPayload(String? payload, {bool tapped = false}) {
    final sync = NotifPayload.syncPart(payload);
    if (tapped) {
      final rid = NotifPayload.recordId(payload);
      if (rid != null) AppState.i.notifications.requestOpen(rid);
    }
    if (!sync.startsWith('sync:')) return;
    _quiet = 0;
    switch (sync.substring(5)) {
      case 'tickets':
        unawaited(_p.syncTickets(force: true));
      case 'fats':
        unawaited(() async {
          await syncPortal(force: true);
          await _p.syncFats(force: true);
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
      // نزامن عند العودة فقط إذا انتهت صلاحية بيانات البوابة (60 ثانية)،
      // ونؤجّل ذلك إن كان فحص الشبكة جارياً (يُنفَّذ عند انتهائه).
      if (!diagHeld) {
        unawaited(syncPortal().then((_) {
          // باقي الأنواع بعدها (كلٌّ حسب صلاحيته) حتى لا تزاحم الاشتراكات والرصيد
          unawaited(_p.syncTickets());
          unawaited(_p.syncFats());
        }));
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
    final payloads = await _delivered();
    for (final p in payloads) {
      onNotificationPayload(p);
    }
  }
}


/// عدّادات تشخيص حقيقية تُقاس على الجهاز نفسه (تظهر من الإعدادات ← تشخيص المزامنة).
class SyncStats {
  static final DateTime appStart = DateTime.now();
  static int? coldToDataMs; // من فتح التطبيق حتى ظهور بيانات (من الكاش أو الشبكة)
  static int? firstNetworkMs; // أول تحديث ناجح من الشبكة
  static int runs = 0, changedRuns = 0, failedRuns = 0, skipped = 0;
  static int reconnects = 0;
  static int lastMs = 0, maxMs = 0, totalMs = 0, requestsInSyncs = 0;
  static int startRss = ProcessInfo.currentRss;
  static int peakRss = ProcessInfo.currentRss;

  static void markCacheShown() {
    coldToDataMs ??= DateTime.now().difference(appStart).inMilliseconds;
  }

  static void record(int ms, int requests,
      {required bool changed, required bool failed}) {
    runs++;
    if (changed) changedRuns++;
    if (failed) failedRuns++;
    lastMs = ms;
    if (ms > maxMs) maxMs = ms;
    totalMs += ms;
    requestsInSyncs += requests;
    if (!failed) {
      firstNetworkMs ??= DateTime.now().difference(appStart).inMilliseconds;
    }
    final rss = ProcessInfo.currentRss;
    if (rss > peakRss) peakRss = rss;
  }

  static String report() {
    final avg = runs == 0 ? 0 : (totalMs / runs).round();
    final rss = ProcessInfo.currentRss;
    if (rss > peakRss) peakRss = rss;
    String mb(int b) => (b / 1048576).toStringAsFixed(0);
    final up = DateTime.now().difference(appStart).inMinutes;
    return [
      'مدة التشغيل: $up دقيقة',
      'ظهور البيانات بعد الفتح: ${coldToDataMs ?? '—'} ms',
      'أول تحديث ناجح من الشبكة: ${firstNetworkMs ?? '—'} ms',
      '—',
      'عدد المزامنات: $runs (تغيّرت: $changedRuns · فشلت: $failedRuns)',
      'تخطّتها الصلاحية: $skipped · عودة اتصال: $reconnects',
      'آخر مزامنة: $lastMs ms · المتوسط: $avg ms · الأطول: $maxMs ms',
      'طلبات الشبكة الكلية: ${FtthApi.requests} (داخل المزامنات: $requestsInSyncs)',
      '—',
      'الذاكرة هسه: ${mb(rss)} MB · الذروة: ${mb(peakRss)} MB · عند البدء: ${mb(startRss)} MB',
    ].join('\n');
  }
}

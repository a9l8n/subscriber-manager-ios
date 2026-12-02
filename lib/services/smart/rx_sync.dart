import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/foundation.dart';

import '../../core/optical_signal.dart';
import 'signal_cache.dart';

/// هوية جهاز المشترك (serial ثم MAC) لربط القراءة بالجهاز؛ فارغ إن لم تتوفر.
String rxDeviceKey(Map<String, dynamic>? device) {
  String v(Object? x) {
    final m = x is Map ? (x['displayValue'] ?? x['name'] ?? '') : (x ?? '');
    final t = '$m'.trim().toLowerCase();
    return t == 'null' || t == '-' ? '' : t;
  }

  final serial = v(device?['ontSerial']);
  if (serial.isNotEmpty) return 's:$serial';
  final mac = v(device?['macAddress']);
  return mac.isEmpty ? '' : 'm:$mac';
}

/// مرشّح للمزامنة: مشترك واحد بمعرّفاته (لا قيم حساسة).
class RxCandidate {
  final String username;
  final String subId;
  final String deviceKey;
  const RxCandidate(this.username, {this.subId = '', this.deviceKey = ''});
}

class RxTarget {
  final String username;
  final String subId;
  final String deviceKey;

  /// 1 ظاهر · 2 إشارة ضعيفة · 3 بلا قراءة · 4 قراءة قديمة · 5 البقية.
  final int tier;
  const RxTarget(this.username, this.tier, {this.subId = '', this.deviceKey = ''});
}

/// ترتيب أولوية المزامنة. جدول العمر منفصل عن عمر العرض: لا طلب كل ساعة لكل المشتركين.
class RxSyncPlanner {
  const RxSyncPlanner._();

  /// الظاهر/الضعيف لا يُعاد جلبه إن كانت قراءته أحدث من هذا.
  static const Duration freshEnough = Duration(hours: 1);

  /// «البقية» لا تُجلب إن كانت قراءتها أحدث من هذا.
  static const Duration restEvery = Duration(hours: 6);

  /// أقصى عدد من «البقية» بجولة واحدة (التدرّج).
  static const int maxRestPerRun = 40;

  static List<RxTarget> plan(
    List<RxCandidate> subs, {
    Set<String> visible = const {},
    DateTime? now,
    SignalReading? Function(String username) lookup = SignalCache.of,
  }) {
    final t = now ?? DateTime.now();
    final vis = {for (final v in visible) v.trim().toLowerCase()};
    final tiers = List.generate(5, (_) => <RxTarget>[]);
    for (final c in subs) {
      final key = c.username.trim().toLowerCase();
      if (key.isEmpty) continue;
      final r = lookup(c.username);
      final hasRx = r != null && SignalCache.validRx(r.rxDbm);
      final age = hasRx ? t.difference(r.at) : null;
      final lvl = hasRx ? OpticalSignal.classify(r.rxDbm) : OpticalLevel.unknown;
      int? tier;
      if (vis.contains(key) && (!hasRx || age! >= freshEnough)) {
        tier = 1;
      } else if (hasRx &&
          (lvl == OpticalLevel.weak ||
              lvl == OpticalLevel.bad ||
              lvl == OpticalLevel.overload) &&
          age! >= freshEnough) {
        tier = 2;
      } else if (!hasRx) {
        tier = 3;
      } else if (OpticalSignal.ageOf(r.at, now: t).index >=
          ReadingAge.old.index) {
        tier = 4;
      } else if (age! >= restEvery) {
        tier = 5;
      }
      if (tier == null) continue;
      tiers[tier - 1].add(RxTarget(c.username, tier,
          subId: c.subId, deviceKey: c.deviceKey));
    }
    // البقية الأقدم قراءةً أولاً وبحد أقصى للجولة
    tiers[4].sort((a, b) {
      final ra = lookup(a.username)?.at, rb = lookup(b.username)?.at;
      if (ra == null || rb == null) return 0;
      return ra.compareTo(rb);
    });
    if (tiers[4].length > maxRestPerRun) {
      tiers[4].removeRange(maxRestPerRun, tiers[4].length);
    }
    return [for (final l in tiers) ...l];
  }
}

enum RxSyncPhase { idle, running, paused, done, partial, cancelled }

@immutable
class RxSyncProgress {
  final RxSyncPhase phase;
  final int total;
  final int done; // طلبات انتهت (ناجحة أو فاشلة)
  final int failed;
  final bool aborted; // توقفت بسبب إخفاقات متتالية (انقطاع/ضغط)
  const RxSyncProgress(this.phase, this.total, this.done, this.failed,
      {this.aborted = false});

  static const idle = RxSyncProgress(RxSyncPhase.idle, 0, 0, 0);

  int get ok => done - failed;

  /// هل يظهر المؤشر؟ (لا شيء عند الخمول أو بعد الإلغاء)
  bool get visible =>
      phase == RxSyncPhase.running ||
      phase == RxSyncPhase.paused ||
      phase == RxSyncPhase.done ||
      phase == RxSyncPhase.partial;

  /// نص قصير. لا يدّعي الاكتمال عند الفشل الجزئي.
  String? get message => switch (phase) {
        RxSyncPhase.idle || RxSyncPhase.cancelled => null,
        RxSyncPhase.running => 'دا نحدّث الباور — $done من $total',
        RxSyncPhase.paused => 'تحديث الباور واگف مؤقتاً — $done من $total',
        RxSyncPhase.done => 'اكتمل تحديث الباور',
        RxSyncPhase.partial => aborted
            ? 'تحديث جزئي للباور — $ok من $total، توقف بسبب الاتصال'
            : 'تحديث جزئي للباور — $ok من $total، فشل $failed',
      };
}

/// طابور جلب محدود التوازي مع تحديد معدل وتراجع تدريجي عند الفشل.
/// لا API جماعي معروف للـONT؛ لذلك: توازي ≤ [maxParallel]، فاصل بين الطلبات، وتراجع أُسّي.
class RxSyncQueue {
  RxSyncQueue({
    required this.fetch,
    this.maxParallel = 3,
    this.minGap = const Duration(milliseconds: 250),
    this.baseBackoff = const Duration(seconds: 2),
    this.maxBackoff = const Duration(seconds: 30),
    this.abortAfterFailures = 6,
    this.shouldPause,
    this.pausePoll = const Duration(milliseconds: 500),
    Future<void> Function(Duration)? sleep,
    DateTime Function()? clock,
  })  : _sleep = sleep ?? Future<void>.delayed,
        _now = clock ?? DateTime.now;

  /// يرجع true إن ردّ الجهاز فعلاً (حتى لو بلا RX)، وfalse عند فشل الطلب.
  final Future<bool> Function(RxTarget) fetch;
  final int maxParallel;
  final Duration minGap, baseBackoff, maxBackoff, pausePoll;
  final int abortAfterFailures;

  /// شرط إيقاف مؤقت (اختبار سرعة جارٍ، عملية تجديد جارية…).
  final bool Function()? shouldPause;
  final Future<void> Function(Duration) _sleep;
  final DateTime Function() _now;

  final ValueNotifier<RxSyncProgress> progress =
      ValueNotifier(RxSyncProgress.idle);

  Future<RxSyncProgress>? _current;
  bool _cancel = false;
  DateTime _nextSlot = DateTime.fromMillisecondsSinceEpoch(0);

  bool get running => _current != null;

  void cancel() => _cancel = true;

  /// جولة واحدة؛ استدعاء ثانٍ أثناء الجولة يعيد نفس الجولة (لا تداخل).
  Future<RxSyncProgress> run(List<RxTarget> targets) =>
      _current ??= _run(targets).whenComplete(() => _current = null);

  Duration _reserve(int consecutiveFailures) {
    final gap = consecutiveFailures == 0
        ? minGap
        : Duration(
            milliseconds: math.min(
                maxBackoff.inMilliseconds,
                baseBackoff.inMilliseconds *
                    (1 << math.min(consecutiveFailures - 1, 10))));
    final n = _now();
    final at = _nextSlot.isAfter(n) ? _nextSlot : n;
    _nextSlot = at.add(gap);
    return at.difference(n);
  }

  Future<RxSyncProgress> _run(List<RxTarget> targets) async {
    _cancel = false;
    final total = targets.length;
    if (total == 0) {
      progress.value = const RxSyncProgress(RxSyncPhase.done, 0, 0, 0);
      return progress.value;
    }
    var next = 0, done = 0, failed = 0, consecutive = 0;
    var aborted = false;
    RxSyncProgress snap(RxSyncPhase p) =>
        RxSyncProgress(p, total, done, failed, aborted: aborted);
    progress.value = snap(RxSyncPhase.running);

    Future<bool> waitIfPaused() async {
      var pausedShown = false;
      while (!_cancel && (shouldPause?.call() ?? false)) {
        if (!pausedShown) {
          progress.value = snap(RxSyncPhase.paused);
          pausedShown = true;
        }
        await _sleep(pausePoll);
      }
      if (pausedShown && !_cancel) progress.value = snap(RxSyncPhase.running);
      return !_cancel;
    }

    Future<void> worker() async {
      while (true) {
        if (_cancel || aborted) return;
        if (!await waitIfPaused()) return;
        if (next >= total) return;
        final t = targets[next++];
        final wait = _reserve(consecutive);
        if (wait > Duration.zero) await _sleep(wait);
        if (_cancel || aborted) return;
        if (!await waitIfPaused()) return;
        var ok = false;
        try {
          ok = await fetch(t);
        } catch (_) {
          ok = false;
        }
        done++;
        if (ok) {
          consecutive = 0;
        } else {
          failed++;
          consecutive++;
          if (consecutive >= abortAfterFailures) aborted = true;
        }
        progress.value = snap(RxSyncPhase.running);
      }
    }

    await Future.wait([
      for (var i = 0; i < math.min(maxParallel, total); i++) worker()
    ]);

    final RxSyncPhase end;
    if (_cancel) {
      end = RxSyncPhase.cancelled;
    } else if (aborted || failed > 0 || done < total) {
      end = RxSyncPhase.partial;
    } else {
      end = RxSyncPhase.done;
    }
    progress.value = snap(end);
    return progress.value;
  }
}

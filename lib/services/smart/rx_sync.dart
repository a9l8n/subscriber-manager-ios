import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/foundation.dart';

import '../../core/optical_signal.dart';
import 'signal_cache.dart';

/// هوية جهاز المشترك: serial و/أو MAC معاً («s:abc|m:aa:bb»). غياب أحدهما من استجابة ناقصة
/// لا يعني تغيّر الجهاز؛ المقارنة بـ[sameDevice] (signal_cache.dart).
String rxDeviceKey(Map<String, dynamic>? device) {
  String v(Object? x) {
    final m = x is Map ? (x['displayValue'] ?? x['name'] ?? '') : (x ?? '');
    final t = '$m'.trim().toLowerCase();
    return t == 'null' || t == '-' ? '' : t;
  }

  final serial = v(device?['ontSerial']);
  final mac = v(device?['macAddress']);
  return [if (serial.isNotEmpty) 's:$serial', if (mac.isNotEmpty) 'm:$mac']
      .join('|');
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
/// الجدولة عادلة: ضمن كل مرتبة الأقدم محاولةً أولاً، والمراتب تُمزج بأوزان (Weighted Round-Robin)
/// فلا تُحرم المراتب الأدنى لو انقطعت الجولة قبل نهايتها.
class RxSyncPlanner {
  const RxSyncPlanner._();

  /// الظاهر/الضعيف لا يُعاد جلبه إن كانت قراءته أحدث من هذا.
  static const Duration freshEnough = Duration(hours: 1);

  /// «البقية» لا تُجلب إن كانت قراءتها أحدث من هذا.
  static const Duration restEvery = Duration(hours: 6);

  /// أوزان المزج لكل مرتبة بالدورة الواحدة (1..5).
  static const List<int> weights = [8, 4, 2, 2, 1];

  static List<RxTarget> plan(
    List<RxCandidate> subs, {
    Set<String> visible = const {},
    DateTime? now,
    SignalReading? Function(String username) lookup = SignalCache.of,
    DateTime? Function(String username)? lastTried,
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
    final epoch = DateTime.fromMillisecondsSinceEpoch(0);
    for (final l in tiers) {
      // الأقدم محاولةً أولاً، ثم الأقدم قراءةً (sort مستقر عبر الفهرس)
      final idx = {for (var i = 0; i < l.length; i++) l[i]: i};
      l.sort((a, b) {
        final ta = lastTried?.call(a.username) ?? epoch;
        final tb = lastTried?.call(b.username) ?? epoch;
        final c = ta.compareTo(tb);
        if (c != 0) return c;
        final ra = lookup(a.username)?.at ?? epoch;
        final rb = lookup(b.username)?.at ?? epoch;
        final d = ra.compareTo(rb);
        return d != 0 ? d : idx[a]!.compareTo(idx[b]!);
      });
    }
    final out = <RxTarget>[];
    final pos = List<int>.filled(5, 0);
    var left = tiers.fold<int>(0, (a, l) => a + l.length);
    while (left > 0) {
      for (var i = 0; i < 5; i++) {
        for (var k = 0; k < weights[i] && pos[i] < tiers[i].length; k++) {
          out.add(tiers[i][pos[i]++]);
          left--;
        }
      }
    }
    return out;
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
  final bool authStopped; // توقفت لانتهاء الجلسة/فشل المصادقة
  final bool budgetStopped; // انتهت الميزانية الزمنية للجولة؛ تُستأنف لاحقاً من نفس المكان
  const RxSyncProgress(this.phase, this.total, this.done, this.failed,
      {this.aborted = false, this.authStopped = false, this.budgetStopped = false});

  static const idle = RxSyncProgress(RxSyncPhase.idle, 0, 0, 0);

  int get ok => done - failed;

  /// المتبقون (لم تُحاوَل بعد). done = المحاوَل (ناجح + فاشل).
  int get remaining => total - done;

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
        RxSyncPhase.partial => authStopped
            ? 'تحديث جزئي للباور — $ok من $total، انتهت الجلسة'
            : budgetStopped
                ? 'دا نحدّث الباور بالتدريج — $ok من $total، نكمل بعد شوية'
                : aborted
            ? 'تحديث جزئي للباور — $ok من $total، توقف بسبب الاتصال'
            : 'تحديث جزئي للباور — $ok من $total، فشل $failed',
      };
}

/// نتيجة جلب واحد: نجاح، فشل، أو تقييد معدل (مع Retry-After إن وُجد).
class RxFetchOutcome {
  final bool ok;
  final bool limited;
  final Duration? retryAfter;

  /// فشل مصادقة/انتهاء جلسة: تتوقف الجولة فوراً (لا فائدة من متابعة الطلبات).
  final bool fatal;
  const RxFetchOutcome._(this.ok, this.limited, this.retryAfter, [this.fatal = false]);
  static const success = RxFetchOutcome._(true, false, null);
  static const failed = RxFetchOutcome._(false, false, null);
  static const authFailed = RxFetchOutcome._(false, false, null, true);
  static RxFetchOutcome rateLimited([Duration? retryAfter]) =>
      RxFetchOutcome._(false, true, retryAfter);
}

/// طابور جلب محدود التوازي بمعدل تكيفي: الفاصل يتبع زمن استجابة الخادم (EWMA)،
/// ويتضاعف عند الأخطاء/تقييد المعدل ويرجع تدريجياً بعد النجاح، ويحترم Retry-After.
/// لا API جماعي معروف للـONT؛ لذلك: توازي ≤ [maxParallel].
class RxSyncQueue {
  RxSyncQueue({
    required this.fetch,
    this.maxParallel = 3,
    this.minGap = const Duration(milliseconds: 100),
    this.baseBackoff = const Duration(seconds: 2),
    this.maxBackoff = const Duration(seconds: 30),
    this.abortAfterFailures = 6,
    this.shouldPause,
    this.pausePoll = const Duration(milliseconds: 500),
    Future<void> Function(Duration)? sleep,
    DateTime Function()? clock,
  })  : _sleep = sleep ?? Future<void>.delayed,
        _now = clock ?? DateTime.now;

  final Future<RxFetchOutcome> Function(RxTarget) fetch;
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
  DateTime _blockedUntil = DateTime.fromMillisecondsSinceEpoch(0);

  /// متوسط زمن الاستجابة (ms) ومعامل العقوبة (1 = طبيعي).
  double latencyMs = 0;
  double penalty = 1;
  int _inflight = 0;

  int get inflight => _inflight;

  /// ينتظر حتى لا يبقى طلب جارٍ (قبل فحص السرعة مثلاً). يرجع true إذا هدأ الطابور قبل المهلة.
  Future<bool> quiesce({Duration timeout = const Duration(seconds: 3)}) async {
    final end = _now().add(timeout);
    while (_inflight > 0) {
      if (!_now().isBefore(end)) return false;
      await _sleep(const Duration(milliseconds: 50));
    }
    return true;
  }

  /// الفاصل الحالي المحسوب بين طلبين (للمراقبة والاختبار).
  Duration get currentGap {
    final byLatency = latencyMs * 0.6 * penalty;
    final ms = byLatency.clamp(
        minGap.inMilliseconds.toDouble(), maxBackoff.inMilliseconds.toDouble());
    return Duration(milliseconds: ms.round());
  }

  bool get running => _current != null;

  void cancel() => _cancel = true;

  /// جولة واحدة؛ استدعاء ثانٍ أثناء الجولة يعيد نفس الجولة (لا تداخل).
  Future<RxSyncProgress> run(List<RxTarget> targets, {Duration? budget}) =>
      _current ??= _run(targets, budget).whenComplete(() => _current = null);

  Duration _reserve(int consecutiveFailures) {
    var gap = currentGap;
    if (consecutiveFailures > 0) {
      final b = Duration(
          milliseconds: math.min(
              maxBackoff.inMilliseconds,
              baseBackoff.inMilliseconds *
                  (1 << math.min(consecutiveFailures - 1, 10))));
      if (b > gap) gap = b;
    }
    final n = _now();
    var at = _nextSlot.isAfter(n) ? _nextSlot : n;
    if (_blockedUntil.isAfter(at)) at = _blockedUntil;
    _nextSlot = at.add(gap);
    return at.difference(n);
  }

  void _learn(RxFetchOutcome o, Duration took) {
    if (o.ok) {
      latencyMs = latencyMs == 0
          ? took.inMilliseconds.toDouble()
          : latencyMs * 0.7 + took.inMilliseconds * 0.3;
      penalty = math.max(1, penalty * 0.8);
    } else {
      penalty = math.min(16, penalty * 2);
      if (o.limited) {
        final ra = o.retryAfter ?? currentGap * 4;
        final until = _now().add(ra);
        if (until.isAfter(_blockedUntil)) _blockedUntil = until;
      }
    }
  }

  Future<RxSyncProgress> _run(List<RxTarget> targets, Duration? budget) async {
    _cancel = false;
    final startedAt = _now();
    var authStopped = false, budgetStopped = false;
    final total = targets.length;
    if (total == 0) {
      progress.value = const RxSyncProgress(RxSyncPhase.done, 0, 0, 0);
      return progress.value;
    }
    var next = 0, done = 0, failed = 0, consecutive = 0;
    var aborted = false;
    RxSyncProgress snap(RxSyncPhase p) =>
        RxSyncProgress(p, total, done, failed,
            aborted: aborted,
            authStopped: authStopped,
            budgetStopped: budgetStopped);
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
        if (_cancel || aborted || authStopped || budgetStopped) return;
        if (!await waitIfPaused()) return;
        if (next >= total) return;
        // ميزانية زمنية: عند انتهائها نتوقف ونكمل لاحقاً من نفس المكان (التقدم محفوظ خارجياً)
        if (budget != null && _now().difference(startedAt) >= budget) {
          budgetStopped = true;
          return;
        }
        final t = targets[next++];
        final wait = _reserve(consecutive);
        if (wait > Duration.zero) await _sleep(wait);
        // لا يتجاوز أي طلب فترة انتظار فرضها الخادم (Retry-After) حتى لو وصلت أثناء نومه
        while (_blockedUntil.isAfter(_now()) && !_cancel) {
          await _sleep(_blockedUntil.difference(_now()));
        }
        if (_cancel || aborted || authStopped) return;
        if (!await waitIfPaused()) return;
        var out = RxFetchOutcome.failed;
        final started = _now();
        _inflight++;
        try {
          out = await fetch(t);
        } catch (_) {
          out = RxFetchOutcome.failed;
        } finally {
          _inflight--;
        }
        _learn(out, _now().difference(started));
        done++;
        if (out.fatal) {
          authStopped = true;
          failed++;
          progress.value = snap(RxSyncPhase.running);
          return;
        }
        if (out.ok) {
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
    } else if (aborted || authStopped || budgetStopped || failed > 0 || done < total) {
      end = RxSyncPhase.partial;
    } else {
      end = RxSyncPhase.done;
    }
    progress.value = snap(end);
    return progress.value;
  }
}

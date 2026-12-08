import 'dart:math' as math;

import 'clock.dart';

/// محدّد معدل بخوارزمية دلو الرموز (token bucket)، في الذاكرة لكل عملية.
///
/// - الساعة قابلة للحقن فتكون الاختبارات حتمية.
/// - المفتاح عادةً عنوان الجهاز أو معرّف الجهاز.
/// - لا يُخزَّن أي سرّ هنا.
class RateLimiter {
  RateLimiter({
    required this.capacity,
    required this.perWindow,
    Clock? clock,
  })  : assert(capacity > 0),
        assert(perWindow > Duration.zero),
        _clock = clock ?? systemClock,
        _perToken = Duration(
            microseconds: perWindow.inMicroseconds ~/ capacity);

  /// أقصى عدد طلبات في النافذة.
  final int capacity;

  /// طول النافذة الزمنية التي تُعاد فيها كل الرموز.
  final Duration perWindow;

  final Clock _clock;
  final Duration _perToken;
  final Map<String, _Bucket> _buckets = {};

  static final math.Random _jitter = math.Random();

  /// يحاول استهلاك رمز. يعيد المدة اللازمة للانتظار إن رُفض (null = سُمح).
  Duration? tryAcquire(String key) {
    final now = _clock();
    final bucket =
        _buckets.putIfAbsent(key, () => _Bucket(capacity.toDouble(), now));
    bucket.refill(now, capacity, _perToken);
    bucket.lastSeen = now;
    if (bucket.tokens >= 1) {
      bucket.tokens -= 1;
      return null;
    }
    final missing = 1 - bucket.tokens;
    return Duration(microseconds: (missing * _perToken.inMicroseconds).ceil());
  }

  /// مهلة مقترحة عند الرفض (بهامش صغير لتجنب الحدّ الدقيق).
  Duration retryAfter(String key) {
    final wait = tryAcquireProbe(key);
    return wait + Duration(milliseconds: 50 + _jitter.nextInt(100));
  }

  Duration tryAcquireProbe(String key) {
    final bucket = _buckets[key];
    if (bucket == null) return Duration.zero;
    bucket.refill(_clock(), capacity, _perToken);
    if (bucket.tokens >= 1) return Duration.zero;
    final missing = 1 - bucket.tokens;
    return Duration(microseconds: (missing * _perToken.inMicroseconds).ceil());
  }

  void reset([String? key]) {
    if (key == null) {
      _buckets.clear();
    } else {
      _buckets.remove(key);
    }
  }

  int get trackedKeys => _buckets.length;

  /// تقليم الدلاء الخاملة حتى لا تنمو الذاكرة بلا حد.
  void prune({Duration idleAfter = const Duration(hours: 1)}) {
    final now = _clock();
    _buckets.removeWhere((_, b) {
      final idle = now.difference(b.lastSeen);
      b.refill(now, capacity, _perToken);
      return b.tokens >= capacity && idle > idleAfter;
    });
  }
}

class _Bucket {
  _Bucket(this.tokens, DateTime now)
      : lastSeen = now,
        _lastRefill = now;

  double tokens;

  /// آخر استعمال فعلي (لا يتغير بإعادة التعبئة) — للتقليم فقط.
  DateTime lastSeen;
  DateTime _lastRefill;

  void refill(DateTime now, int capacity, Duration perToken) {
    final elapsed = now.difference(_lastRefill);
    if (elapsed <= Duration.zero) return;
    final gained = elapsed.inMicroseconds / perToken.inMicroseconds;
    tokens = math.min(capacity.toDouble(), tokens + gained);
    _lastRefill = now;
  }
}

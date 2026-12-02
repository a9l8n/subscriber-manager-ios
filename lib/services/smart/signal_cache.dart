/// آخر قراءة ضوئية (RX) فعلية لكل مشترك، مع تاريخ قصير للقراءات الصالحة.
///
/// قواعد السلامة:
/// - القراءة غير الصالحة (null / 0 / خارج المدى الفيزيائي) لا تستبدل قراءة صالحة محفوظة.
/// - الرد الأقدم (يصل متأخراً) لا يستبدل قراءة أحدث.
/// - [SignalReading.at] هو وقت القراءة الفعلية من الجهاز، لا وقت تحميلها من الكاش.
/// - تبديل جهاز المشترك (serial/MAC مختلف) يلغي القراءات السابقة المرتبطة بالجهاز القديم.
/// - فشل جلب القراءة ليس انقطاع اتصال: حالة الـONT تُحدَّث فقط عندما يردّ الجهاز فعلاً.
class RxPoint {
  final double rx;
  final DateTime at;
  const RxPoint(this.rx, this.at);
}

/// حالة اتجاه الإشارة لمشترك (Hysteresis): مستقرة أو متدهورة مؤكدة.
enum TrendState { stable, degraded }

enum TrendEventKind { degraded, recovered }

class TrendEvent {
  final String username;
  final TrendEventKind kind;
  final double baseline;
  final double current;
  final DateTime since;
  const TrendEvent(
      this.username, this.kind, this.baseline, this.current, this.since);

  double get deltaDb => current - baseline;
}

class SignalReading {
  final double? rxDbm;
  final String status; // 'Up' | 'Down' | ''
  final DateTime at; // وقت آخر قراءة RX صالحة فعلية
  final DateTime? statusAt; // وقت آخر ردّ فعلي بحالة الـONT
  final String source; // detail | sync | ...
  final String subId;
  final String deviceKey;
  final List<RxPoint> history;
  final TrendState trend;
  final double? baseline;
  final DateTime? trendSince;

  const SignalReading(
    this.rxDbm,
    this.status,
    this.at, {
    this.statusAt,
    this.source = '',
    this.subId = '',
    this.deviceKey = '',
    this.history = const [],
    this.trend = TrendState.stable,
    this.baseline,
    this.trendSince,
  });

  SignalReading copyWith({
    double? rxDbm,
    String? status,
    DateTime? at,
    DateTime? statusAt,
    String? source,
    String? subId,
    String? deviceKey,
    List<RxPoint>? history,
    TrendState? trend,
    double? baseline,
    DateTime? trendSince,
    bool clearBaseline = false,
  }) =>
      SignalReading(
        rxDbm ?? this.rxDbm,
        status ?? this.status,
        at ?? this.at,
        statusAt: statusAt ?? this.statusAt,
        source: source ?? this.source,
        subId: subId ?? this.subId,
        deviceKey: deviceKey ?? this.deviceKey,
        history: history ?? this.history,
        trend: trend ?? this.trend,
        baseline: clearBaseline ? null : (baseline ?? this.baseline),
        trendSince: clearBaseline ? null : (trendSince ?? this.trendSince),
      );

  Map<String, dynamic> toJson() => {
        'rx': rxDbm,
        'st': status,
        'at': at.toIso8601String(),
        if (statusAt != null) 'sa': statusAt!.toIso8601String(),
        if (source.isNotEmpty) 'src': source,
        if (subId.isNotEmpty) 'sid': subId,
        if (deviceKey.isNotEmpty) 'dk': deviceKey,
        if (history.isNotEmpty)
          'h': [
            for (final p in history) [p.rx, p.at.millisecondsSinceEpoch]
          ],
        if (trend == TrendState.degraded) 'tr': 'd',
        if (baseline != null) 'bl': baseline,
        if (trendSince != null) 'ts': trendSince!.toIso8601String(),
      };

  static SignalReading? fromJson(Object? v) {
    if (v is! Map) return null;
    final at = DateTime.tryParse('${v['at'] ?? ''}');
    if (at == null) return null;
    final rx = v['rx'];
    final hist = <RxPoint>[];
    final h = v['h'];
    if (h is List) {
      for (final e in h) {
        if (e is List && e.length == 2 && e[0] is num && e[1] is num) {
          hist.add(RxPoint((e[0] as num).toDouble(),
              DateTime.fromMillisecondsSinceEpoch((e[1] as num).toInt())));
        }
      }
    }
    final r = rx is num ? rx.toDouble() : null;
    // قراءة قديمة الصيغة (بلا تاريخ): تُعدّ نقطة التاريخ الوحيدة إن كانت صالحة
    if (hist.isEmpty && SignalCache.validRx(r)) hist.add(RxPoint(r!, at));
    return SignalReading(
      r,
      '${v['st'] ?? ''}',
      at,
      statusAt: DateTime.tryParse('${v['sa'] ?? ''}'),
      source: '${v['src'] ?? ''}',
      subId: '${v['sid'] ?? ''}',
      deviceKey: '${v['dk'] ?? ''}',
      history: hist,
      // حالة «متدهورة» بلا خط أساس بيانات تالفة: تُعاد مستقرة
      trend: (v['tr'] == 'd' && v['bl'] is num)
          ? TrendState.degraded
          : TrendState.stable,
      baseline: v['bl'] is num ? (v['bl'] as num).toDouble() : null,
      trendSince: DateTime.tryParse('${v['ts'] ?? ''}'),
    );
  }
}

/// نتيجة تسجيل قراءة (للاختبار والتتبع).
enum RecordResult { accepted, statusOnly, ignoredInvalid, ignoredOlder, ignoredEmpty }

class SignalCache {
  SignalCache._();

  static final Map<String, SignalReading> _byUser = {};

  /// يُستدعى عند تأكيد تدهور/تحسن (مرة واحدة لكل حلقة).
  static void Function(TrendEvent e)? onTrend;

  static const int maxHistory = 8;

  /// تدهور مؤكد: هبوط ≥ [degradeDb] عن خط الأساس بقراءتين متتاليتين.
  static const double degradeDb = 3.0;

  /// عودة مؤكدة: ضمن [recoverDb] من خط الأساس بقراءتين متتاليتين (Hysteresis: أضيق من حد التدهور).
  static const double recoverDb = 1.5;

  /// أقل فاصل بين نقطتين بالتاريخ لنفس القيمة (يمنع ملء التاريخ بنفس القراءة).
  static const Duration minPointGap = Duration(minutes: 20);

  /// RX منطقي لـONU: صفر أو null أو خارج المدى ليست قراءة.
  static bool validRx(double? rx) =>
      rx != null && rx.isFinite && rx != 0 && rx > -50 && rx < 10;

  static String _key(String u) => u.trim().toLowerCase();

  /// يسجّل نتيجة جلب. [at] = وقت القراءة (بداية الطلب) لترتيب الردود المتأخرة.
  static RecordResult record(
    String username,
    String status,
    double? rx, {
    DateTime? now,
    DateTime? at,
    String source = 'detail',
    String subId = '',
    String deviceKey = '',
    void Function(Map<String, dynamic>)? persist,
  }) {
    final key = _key(username);
    if (key.isEmpty) return RecordResult.ignoredEmpty;
    final when = at ?? now ?? DateTime.now();
    var old = _byUser[key];

    // تبديل الجهاز: القراءات المرتبطة بالجهاز السابق لا تصلح للجديد
    if (old != null &&
        deviceKey.isNotEmpty &&
        old.deviceKey.isNotEmpty &&
        old.deviceKey != deviceKey) {
      _byUser.remove(key);
      old = null;
    }

    final ok = validRx(rx);

    // الرد الأقدم من القراءة المحفوظة لا يستبدلها
    if (old != null && when.isBefore(old.at) && ok) {
      return RecordResult.ignoredOlder;
    }

    if (!ok) {
      // لا قراءة صالحة: نحدّث حالة الـONT فقط (إن كان هناك ردّ فعلي) ونبقي آخر RX صالحة
      if (status.isEmpty) return RecordResult.ignoredInvalid;
      if (old == null) return RecordResult.ignoredInvalid;
      if (old.statusAt != null && when.isBefore(old.statusAt!)) {
        return RecordResult.ignoredOlder;
      }
      _byUser[key] = old.copyWith(status: status, statusAt: when);
      persist?.call(export());
      return RecordResult.statusOnly;
    }

    final hist = <RxPoint>[...?old?.history];
    final last = hist.isEmpty ? null : hist.last;
    if (last == null ||
        last.rx != rx ||
        when.difference(last.at) >= minPointGap) {
      hist.add(RxPoint(rx!, when));
      while (hist.length > maxHistory) {
        hist.removeAt(0);
      }
    } else {
      hist[hist.length - 1] = RxPoint(rx!, when);
    }

    var next = SignalReading(
      rx,
      status,
      when,
      statusAt: when,
      source: source,
      subId: subId.isNotEmpty ? subId : (old?.subId ?? ''),
      deviceKey: deviceKey.isNotEmpty ? deviceKey : (old?.deviceKey ?? ''),
      history: hist,
      trend: old?.trend ?? TrendState.stable,
      baseline: old?.baseline,
      trendSince: old?.trendSince,
    );
    final ev = _evaluateTrend(key, next);
    if (ev != null) {
      next = ev.$1;
    }
    _byUser[key] = next;
    persist?.call(export());
    if (ev != null) {
      try {
        onTrend?.call(ev.$2);
      } catch (_) {}
    }
    return RecordResult.accepted;
  }

  static double _median(List<double> v) {
    final s = [...v]..sort();
    final m = s.length ~/ 2;
    return s.length.isOdd ? s[m] : (s[m - 1] + s[m]) / 2;
  }

  /// منطق الاتجاه: يحتاج 3 قراءات صالحة على الأقل، والتأكيد بقراءتين متتاليتين (عينة شاذة واحدة لا تكفي).
  static (SignalReading, TrendEvent)? _evaluateTrend(
      String username, SignalReading r) {
    final h = r.history;
    if (h.length < 3) return null;
    final a = h[h.length - 1].rx, b = h[h.length - 2].rx;
    if (r.trend == TrendState.stable) {
      final base = _median([for (final p in h.sublist(0, h.length - 2)) p.rx]);
      if (a - base <= -degradeDb && b - base <= -degradeDb) {
        final ev = TrendEvent(username, TrendEventKind.degraded, base, a, r.at);
        return (
          r.copyWith(
              trend: TrendState.degraded, baseline: base, trendSince: r.at),
          ev
        );
      }
      return null;
    }
    final base = r.baseline;
    if (base == null) return null;
    if (a - base >= -recoverDb && b - base >= -recoverDb) {
      final ev = TrendEvent(
          username, TrendEventKind.recovered, base, a, r.trendSince ?? r.at);
      return (r.copyWith(trend: TrendState.stable, clearBaseline: true), ev);
    }
    return null;
  }

  static SignalReading? of(String username) => _byUser[_key(username)];

  static Map<String, dynamic> export() =>
      {for (final e in _byUser.entries) e.key: e.value.toJson()};

  static void load(Object? raw) {
    _byUser.clear();
    if (raw is! Map) return;
    for (final e in raw.entries) {
      final r = SignalReading.fromJson(e.value);
      if (r != null) _byUser['${e.key}'] = r;
    }
  }

  static bool get isEmpty => _byUser.isEmpty;
  static int get length => _byUser.length;

  static void clearForTest() {
    _byUser.clear();
    onTrend = null;
  }
}

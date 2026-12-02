/// آخر قراءة ضوئية (RX) فعلية لكل مشترك، مع تاريخ قصير للقراءات الصالحة.
///
/// قواعد السلامة:
/// - القراءة غير الصالحة (null / 0 / خارج المدى الفيزيائي) لا تستبدل قراءة صالحة محفوظة.
/// - الرد الأقدم (يصل متأخراً) لا يستبدل قراءة أحدث.
/// - [SignalReading.at] هو وقت القراءة الفعلية من الجهاز، لا وقت تحميلها من الكاش.
/// - تبديل جهاز المشترك (serial/MAC مختلف) يلغي القراءات السابقة المرتبطة بالجهاز القديم.
/// - فشل جلب القراءة ليس انقطاع اتصال: حالة الـONT تُحدَّث فقط عندما يردّ الجهاز فعلاً.
Map<String, String> _deviceParts(String key) {
  final out = <String, String>{};
  for (final p in key.split('|')) {
    if (p.length > 2 && p[1] == ':') out[p.substring(0, 1)] = p.substring(2);
  }
  return out;
}

/// هل المفتاحان لنفس الجهاز؟ null عند عدم كفاية المعلومات (لا مقارنة ممكنة):
/// true إن تطابق معرّف مشترك؛ false فقط إذا وُجد نوع معرّف بالطرفين وكلها مختلفة.
/// غياب serial أو MAC من استجابة ناقصة ليس دليل تبديل.
bool? sameDevice(String a, String b) {
  final pa = _deviceParts(a), pb = _deviceParts(b);
  var compared = false;
  for (final k in pa.keys) {
    if (!pb.containsKey(k)) continue;
    if (pa[k] == pb[k]) return true;
    compared = true;
  }
  return compared ? false : null;
}

String _mergeKeys(String a, String b) {
  final m = {..._deviceParts(a), ..._deviceParts(b)};
  return [for (final k in ['s', 'm']) if (m.containsKey(k)) '$k:${m[k]}'].join('|');
}

/// سجل جهاز سابق (بعد تبديل مؤكد): يُحفظ منفصلاً ولا يُعرض كقراءة الجهاز الجديد.
class ArchivedDevice {
  final String deviceKey;
  final List<RxPoint> history;
  final DateTime endedAt;
  const ArchivedDevice(this.deviceKey, this.history, this.endedAt);

  Map<String, dynamic> toJson() => {
        'dk': deviceKey,
        'e': endedAt.toIso8601String(),
        'h': [for (final p in history) [p.rx, p.at.millisecondsSinceEpoch]],
      };

  static ArchivedDevice? fromJson(Object? v) {
    if (v is! Map) return null;
    final e = DateTime.tryParse('${v['e'] ?? ''}');
    if (e == null) return null;
    final h = <RxPoint>[];
    if (v['h'] is List) {
      for (final x in v['h'] as List) {
        if (x is List && x.length == 2 && x[0] is num && x[1] is num) {
          h.add(RxPoint((x[0] as num).toDouble(),
              DateTime.fromMillisecondsSinceEpoch((x[1] as num).toInt())));
        }
      }
    }
    return ArchivedDevice('${v['dk'] ?? ''}', h, e);
  }
}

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

  /// مفتاح جهاز مختلف شوهد مرة واحدة (لم يُؤكَّد التبديل بعد).
  final String pendingDeviceKey;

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
    this.pendingDeviceKey = '',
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
    String? pendingDeviceKey,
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
        pendingDeviceKey: pendingDeviceKey ?? this.pendingDeviceKey,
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
        if (pendingDeviceKey.isNotEmpty) 'pk': pendingDeviceKey,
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
      pendingDeviceKey: '${v['pk'] ?? ''}',
    );
  }
}

/// نتيجة تسجيل قراءة (للاختبار والتتبع).
enum RecordResult {
  accepted,
  statusOnly,
  ignoredInvalid,
  ignoredOlder,
  ignoredEmpty,

  /// جهاز مختلف شوهد أول مرة: القراءة لم تُدمج بانتظار تأكيد التبديل.
  pendingDevice,
}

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

    // الجهاز: التبديل لا يُعتبر إلا بمعرّف مختلف مؤكد بمشاهدتين متتاليتين.
    // غياب serial/MAC من استجابة ناقصة ليس تبديلاً، والقراءة المشكوك بجهازها لا تُخلط بالقديمة.
    var mergedKey = deviceKey;
    if (old != null && deviceKey.isNotEmpty && old.deviceKey.isNotEmpty) {
      final same = sameDevice(old.deviceKey, deviceKey);
      if (same == false) {
        final confirmed = old.pendingDeviceKey.isNotEmpty &&
            sameDevice(old.pendingDeviceKey, deviceKey) == true;
        if (!confirmed) {
          _byUser[key] = old.copyWith(pendingDeviceKey: deviceKey);
          persist?.call(export());
          return RecordResult.pendingDevice;
        }
        // تبديل مؤكد: سجل الجهاز السابق يُحفظ منفصلاً ثم نبدأ بجهاز جديد
        final list = _archive.putIfAbsent(key, () => []);
        list.add(ArchivedDevice(old.deviceKey, old.history, when));
        while (list.length > 3) {
          list.removeAt(0);
        }
        _byUser.remove(key);
        old = null;
      } else {
        mergedKey = _mergeKeys(old.deviceKey, deviceKey);
      }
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
      deviceKey: mergedKey.isNotEmpty ? mergedKey : (old?.deviceKey ?? ''),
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

  /// سجلات الأجهزة السابقة (منفصلة عن القراءة الحالية).
  static final Map<String, List<ArchivedDevice>> _archive = {};

  static List<ArchivedDevice> archiveOf(String username) =>
      List.unmodifiable(_archive[_key(username)] ?? const []);

  static Map<String, dynamic> export() => {
        for (final e in _byUser.entries) e.key: e.value.toJson(),
        if (_archive.isNotEmpty)
          '__archive': {
            for (final e in _archive.entries)
              e.key: [for (final a in e.value) a.toJson()]
          },
      };

  static void load(Object? raw) {
    _byUser.clear();
    _archive.clear();
    if (raw is! Map) return;
    final arch = raw['__archive'];
    if (arch is Map) {
      for (final e in arch.entries) {
        if (e.value is! List) continue;
        final l = [
          for (final x in e.value as List)
            if (ArchivedDevice.fromJson(x) != null) ArchivedDevice.fromJson(x)!
        ];
        if (l.isNotEmpty) _archive['${e.key}'] = l;
      }
    }
    for (final e in raw.entries) {
      if (e.key == '__archive') continue;
      final r = SignalReading.fromJson(e.value);
      if (r != null) _byUser['${e.key}'] = r;
    }
  }

  /// يحذف قراءات/أرشيف مستخدمين لم يعودوا موجودين بالنظام (يحدّ حجم السجل).
  /// لا يمسّ أي مستخدم موجود، فلا تُحذف آخر قراءة صالحة لمشترك حالي.
  static int prune(Set<String> existing) {
    final keep = {for (final u in existing) _key(u)};
    final gone = _byUser.keys.where((k) => !keep.contains(k)).toList();
    for (final k in gone) {
      _byUser.remove(k);
    }
    _archive.removeWhere((k, _) => !keep.contains(k));
    return gone.length;
  }

  static bool get isEmpty => _byUser.isEmpty;
  static int get length => _byUser.length;

  static void clearForTest() {
    _byUser.clear();
    _archive.clear();
    onTrend = null;
  }
}

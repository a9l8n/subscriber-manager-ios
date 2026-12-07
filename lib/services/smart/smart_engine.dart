import 'reminder_eligibility.dart';
import '../../core/arabic_count.dart';
import '../../core/optical_signal.dart';
import '../../models/subscriber.dart';

/// حالات المشترك الدلالية (كل واحدة لها لون وأيقونة ونص، ولا يُعتمد اللون وحده).
enum StatusKind { expired, nearEnd, debt, technical, suspended, active }

/// الإجراء الذكي المقترح لكل مشترك (لا يُنفَّذ شيء تلقائياً؛ المستخدم يؤكد دائماً).
enum SmartActionKind {
  renew,
  remind,
  followRenewal,
  pay,
  followPromise,
  checkSignal,
  checkConnection,
  resume,
  details,
}

/// مدخلات المحرك: قيم جاهزة، فلا يلمس المحرك قاعدة البيانات ولا الشبكة.
class SmartInput {
  final String id;
  final String name;
  final SubStatus status;
  final int daysLeft;
  final double hoursLeft; // ساعات حتى الانتهاء (سالب بعد الانتهاء)
  final bool connected;
  final bool hasPanel;
  final bool suspended;
  final double debt;
  final DateTime? promiseDay;
  final DateTime? lastReminder;
  final double? rxDbm;
  final DateTime? signalAt;
  final String ontStatus; // 'Up' | 'Down' | ''
  final double sensitivityDbm;
  final DateTime now;

  const SmartInput({
    required this.id,
    required this.name,
    required this.status,
    required this.daysLeft,
    this.hoursLeft = 0,
    this.connected = false,
    this.hasPanel = true,
    this.suspended = false,
    this.debt = 0,
    this.promiseDay,
    this.lastReminder,
    this.rxDbm,
    this.signalAt,
    this.ontStatus = '',
    this.sensitivityDbm = -27,
    required this.now,
  });

  factory SmartInput.fromSubscriber(
    Subscriber s, {
    required DateTime now,
    DateTime? promiseDay,
    DateTime? lastReminder,
    double? rxDbm,
    DateTime? signalAt,
    String ontStatus = '',
    double sensitivityDbm = -27,
  }) =>
      SmartInput(
        id: s.id,
        name: s.name,
        status: s.status,
        daysLeft: s.daysLeft,
        hoursLeft: s.end.difference(now).inMinutes / 60.0,
        connected: s.connected,
        hasPanel: s.panelId != null,
        suspended: s.suspended,
        debt: s.debt,
        promiseDay: promiseDay,
        lastReminder: lastReminder,
        rxDbm: rxDbm,
        signalAt: signalAt,
        ontStatus: ontStatus,
        sensitivityDbm: sensitivityDbm,
        now: now,
      );
}

/// أوزان وقواعد قابلة للتعديل (تُحفظ محلياً).
class SmartRules {
  /// أيام الانتظار بين تذكيرين لنفس المشترك قبل أن يُعدّ «يحتاج تذكيراً» من جديد.
  final int reminderGapDays;

  /// عمر قراءة الإشارة (بالساعات) الذي بعده تُعدّ قديمة ولا تُستعمل للتنبيه.
  final int signalFreshHours;

  /// أقل دين يُدخل المشترك في وضع الأولوية.
  final double priorityMinDebt;

  /// الأنواع التي تُدخل المشترك في وضع الأولوية.
  final Set<StatusKind> priorityKinds;

  /// ترتيب لون الحالة عند تعدد الحالات (الأول = الأعلى أولوية).
  final List<StatusKind> kindOrder;

  const SmartRules({
    this.reminderGapDays = 2,
    this.signalFreshHours = 72,
    this.priorityMinDebt = 1,
    this.priorityKinds = const {
      StatusKind.expired,
      StatusKind.nearEnd,
      StatusKind.debt,
      StatusKind.technical,
      StatusKind.suspended,
    },
    this.kindOrder = const [
      StatusKind.expired,
      StatusKind.debt,
      StatusKind.suspended,
      StatusKind.technical,
      StatusKind.nearEnd,
      StatusKind.active,
    ],
  });

  static const defaults = SmartRules();

  SmartRules copyWith({
    int? reminderGapDays,
    int? signalFreshHours,
    double? priorityMinDebt,
    Set<StatusKind>? priorityKinds,
    List<StatusKind>? kindOrder,
  }) =>
      SmartRules(
        reminderGapDays: reminderGapDays ?? this.reminderGapDays,
        signalFreshHours: signalFreshHours ?? this.signalFreshHours,
        priorityMinDebt: priorityMinDebt ?? this.priorityMinDebt,
        priorityKinds: priorityKinds ?? this.priorityKinds,
        kindOrder: kindOrder ?? this.kindOrder,
      );

  Map<String, dynamic> toJson() => {
        'gap': reminderGapDays,
        'sig': signalFreshHours,
        'minDebt': priorityMinDebt,
        'kinds': [for (final k in priorityKinds) k.name],
        'order': [for (final k in kindOrder) k.name],
      };

  static StatusKind? _kind(Object? n) {
    for (final k in StatusKind.values) {
      if (k.name == n) return k;
    }
    return null;
  }

  static SmartRules fromJson(Object? raw) {
    if (raw is! Map) return defaults;
    final kinds = <StatusKind>{
      for (final e in (raw['kinds'] is List ? raw['kinds'] as List : const []))
        if (_kind(e) != null) _kind(e)!
    };
    final order = <StatusKind>[
      for (final e in (raw['order'] is List ? raw['order'] as List : const []))
        if (_kind(e) != null) _kind(e)!
    ];
    // يجب أن يحوي الترتيب كل الأنواع مرة واحدة، وإلا نعود للافتراضي
    final okOrder = order.toSet().length == StatusKind.values.length &&
        order.length == StatusKind.values.length;
    int intOr(Object? v, int d, int lo, int hi) =>
        v is num ? v.toInt().clamp(lo, hi) : d;
    return SmartRules(
      reminderGapDays: intOr(raw['gap'], defaults.reminderGapDays, 1, 30),
      signalFreshHours: intOr(raw['sig'], defaults.signalFreshHours, 1, 720),
      priorityMinDebt:
          raw['minDebt'] is num ? (raw['minDebt'] as num).toDouble() : 1,
      priorityKinds: kinds.isEmpty ? defaults.priorityKinds : kinds,
      kindOrder: okOrder ? order : defaults.kindOrder,
    );
  }
}

/// ناتج التقييم لمشترك واحد.
class SmartVerdict {
  final StatusKind primary;
  final List<StatusKind> secondary;
  final SmartActionKind action;
  final String actionLabel;
  final String reason;
  final String statusLine;
  final String? technicalNote;
  final bool needsReminder;
  final bool promiseDue;
  final bool overdueDebt;
  final bool offline;
  final bool weakSignal;
  final bool badSignal;
  final bool inPriority;
  final int score;

  const SmartVerdict({
    required this.primary,
    required this.secondary,
    required this.action,
    required this.actionLabel,
    required this.reason,
    required this.statusLine,
    required this.technicalNote,
    required this.needsReminder,
    required this.promiseDue,
    required this.overdueDebt,
    required this.offline,
    required this.weakSignal,
    required this.badSignal,
    required this.inPriority,
    required this.score,
  });
}

class SmartEngine {
  SmartEngine._();

  static DateTime _day(DateTime d) => DateTime(d.year, d.month, d.day);

  /// «بعد يومين و5 ساعات» / «خلص قبل 3 أيام» / «يخلص اليوم».
  static String remainingText(int daysLeft, double hoursLeft) {
    if (daysLeft < 0 || hoursLeft < 0) {
      final d = daysLeft < 0 ? -daysLeft : 0;
      if (d == 0) return 'خلص اليوم';
      return 'خلص قبل ${d == 1 ? 'يوم' : ArabicCount.days(d)}';
    }
    if (daysLeft == 0) {
      final h = hoursLeft.floor();
      return h <= 0 ? 'يخلص خلال ساعة' : 'يخلص اليوم (بعد ${ArabicCount.hours(h)})';
    }
    final h = (hoursLeft - daysLeft * 24).round().clamp(0, 23);
    final days = ArabicCount.days(daysLeft);
    return h > 0 ? 'بعد $days و${ArabicCount.hours(h)}' : 'بعد $days';
  }

  static SmartVerdict evaluate(SmartInput s,
      {SmartRules rules = SmartRules.defaults}) {
    final expired = s.status == SubStatus.expired || s.hoursLeft < 0;
    final nearEnd = !expired && s.status == SubStatus.nearEnd;
    final hasDebt = s.debt > 0;
    final today = _day(s.now);
    final promiseDue = hasDebt &&
        s.promiseDay != null &&
        !_day(s.promiseDay!).isAfter(today);
    final overdueDebt = hasDebt && (promiseDue || expired);
    final offline = s.hasPanel && !s.connected && !s.suspended && !expired;

    final fresh = s.signalAt != null &&
        s.now.difference(s.signalAt!).inHours <= rules.signalFreshHours;
    final rx = fresh ? s.rxDbm : null;
    // التصنيف من المقيّم الموحد (نفس العتبات بكل الشاشات): ضعيفة أو سيئة = تنبيه فني
    final rxLevel = OpticalSignal.classify(rx, sensitivity: s.sensitivityDbm);
    final badSignal = rxLevel == OpticalLevel.bad;
    final weakSignal = badSignal || rxLevel == OpticalLevel.weak;
    final ontDown = fresh && s.ontStatus == 'Down';
    final technical = (weakSignal || ontDown || offline) && !s.suspended;

    final reminded = s.lastReminder != null &&
        s.now.difference(s.lastReminder!).inDays < rules.reminderGapDays;
    final needsReminder =
        (ReminderEligibility.expiry(expired: expired, nearEnd: nearEnd) ||
            ReminderEligibility.debt(s.debt)) && !reminded && !s.suspended;

    final present = <StatusKind>{
      if (expired) StatusKind.expired,
      if (nearEnd) StatusKind.nearEnd,
      if (hasDebt) StatusKind.debt,
      if (technical) StatusKind.technical,
      if (s.suspended) StatusKind.suspended,
    };
    final ordered = [
      for (final k in rules.kindOrder)
        if (present.contains(k)) k
    ];
    final primary = ordered.isEmpty ? StatusKind.active : ordered.first;
    final secondary =
        ordered.length > 1 ? ordered.sublist(1) : const <StatusKind>[];

    // ---- الإجراء الذكي (سبب واضح لكل اقتراح) ----
    SmartActionKind action;
    String label;
    String reason;
    if (s.suspended && !expired) {
      action = SmartActionKind.resume;
      label = 'استئناف الخدمة';
      reason = 'الخدمة مقطوعة إدارياً';
    } else if (expired) {
      action = SmartActionKind.renew;
      label = 'تجديد الاشتراك';
      reason = 'اشتراكه منتهٍ (${remainingText(s.daysLeft, s.hoursLeft)})';
    } else if (nearEnd && needsReminder) {
      action = SmartActionKind.remind;
      label = 'إرسال تذكير';
      reason = s.lastReminder == null
          ? 'قريب الانتهاء ولم يُذكَّر بعد'
          : 'قريب الانتهاء ومرّت ${rules.reminderGapDays}+ يوم على آخر تذكير';
    } else if (nearEnd) {
      action = SmartActionKind.followRenewal;
      label = 'متابعة التجديد';
      reason = 'قريب الانتهاء وتم تذكيره';
    } else if (promiseDue) {
      action = SmartActionKind.followPromise;
      label = 'متابعة الوعد';
      reason = 'حلّ موعد وعد التسديد';
    } else if (hasDebt) {
      action = SmartActionKind.pay;
      label = 'سجل تسديد';
      reason = 'عليه دين مستحق';
    } else if (weakSignal) {
      action = SmartActionKind.checkSignal;
      label = 'فحص الإشارة';
      reason = badSignal
          ? 'إشارة الألياف أقل من حد الحساسية'
          : 'إشارة الألياف قريبة من حد الحساسية';
    } else if (offline || ontDown) {
      action = SmartActionKind.checkConnection;
      label = 'فحص الاتصال';
      reason = ontDown ? 'جهاز ONT غير متصل' : 'اشتراكه ساري لكنه غير متصل هسه';
    } else if (s.suspended) {
      action = SmartActionKind.resume;
      label = 'استئناف الخدمة';
      reason = 'الخدمة مقطوعة إدارياً';
    } else {
      action = SmartActionKind.details;
      label = 'التفاصيل';
      reason = 'اشتراك ساري وماكو مشاكل';
    }

    String? techNote;
    if (rx != null && weakSignal) {
      techNote = 'RX ${rx.toStringAsFixed(1)} dBm';
    } else if (ontDown) {
      techNote = 'ONT غير متصل';
    } else if (offline) {
      techNote = 'غير متصل حالياً';
    }

    bool wants(StatusKind k) => rules.priorityKinds.contains(k);
    final inPriority = (wants(StatusKind.expired) && expired) ||
        (wants(StatusKind.nearEnd) && nearEnd) ||
        (wants(StatusKind.debt) && hasDebt && s.debt >= rules.priorityMinDebt) ||
        (wants(StatusKind.technical) && technical) ||
        (wants(StatusKind.suspended) && s.suspended);

    return SmartVerdict(
      primary: primary,
      secondary: secondary,
      action: action,
      actionLabel: label,
      reason: reason,
      statusLine: remainingText(s.daysLeft, s.hoursLeft),
      technicalNote: techNote,
      needsReminder: needsReminder,
      promiseDue: promiseDue,
      overdueDebt: overdueDebt,
      offline: offline,
      weakSignal: weakSignal,
      badSignal: badSignal,
      inPriority: inPriority,
      score: _score(s,
          expired: expired,
          nearEnd: nearEnd,
          hasDebt: hasDebt,
          promiseDue: promiseDue,
          offline: offline,
          weak: weakSignal,
          bad: badSignal,
          needsReminder: needsReminder),
    );
  }

  static int _score(SmartInput s,
      {required bool expired,
      required bool nearEnd,
      required bool hasDebt,
      required bool promiseDue,
      required bool offline,
      required bool weak,
      required bool bad,
      required bool needsReminder}) {
    var v = 0;
    if (s.suspended) v += 400;
    if (expired) {
      final over = s.daysLeft < 0 ? -s.daysLeft : 0;
      v += 800 + (over > 30 ? 30 : over);
    }
    if (nearEnd) v += 600 + (3 - s.daysLeft).clamp(0, 3) * 20;
    if (promiseDue) v += 700;
    if (hasDebt) {
      final k = (s.debt / 10000).floor();
      v += 300 + (k > 200 ? 200 : k);
    }
    if (bad) {
      v += 250;
    } else if (weak) {
      v += 150;
    }
    if (offline) v += 200;
    if (needsReminder) v += 50;
    return v;
  }

  /// ترتيب مستقر: الدرجة تنازلياً، ثم الاسم، ثم المعرّف — فلا تقفز البطاقات عند المزامنة.
  static int compare(({SmartVerdict v, SmartInput i}) a,
      ({SmartVerdict v, SmartInput i}) b) {
    final c = b.v.score.compareTo(a.v.score);
    if (c != 0) return c;
    final n = a.i.name.compareTo(b.i.name);
    if (n != 0) return n;
    return a.i.id.compareTo(b.i.id);
  }
}

import '../smart/reminder_eligibility.dart';
import 'gateway_models.dart';

/// توقيت بغداد ثابت UTC+3 (العراق بلا توقيت صيفي).
class Baghdad {
  static const offset = Duration(hours: 3);
  static DateTime local(DateTime utc) => utc.toUtc().add(offset);
  static DateTime dayStartUtc(DateTime utc) {
    final l = local(utc);
    return DateTime.utc(l.year, l.month, l.day).subtract(offset);
  }

  static String dayKey(DateTime utc) {
    final l = local(utc);
    return '${l.year}-${l.month.toString().padLeft(2, '0')}-${l.day.toString().padLeft(2, '0')}';
  }

  /// فرق الأيام التقويمية بتوقيت بغداد (to - from).
  static int daysBetween(DateTime fromUtc, DateTime toUtc) =>
      dayStartUtc(toUtc).difference(dayStartUtc(fromUtc)).inHours ~/ 24;
}

enum RuleMode { auto, review, off }

/// إعداد قاعدة واحدة (مستقل لكل نوع حدث).
class RuleConfig {
  final String id, eventType, templateKey;
  final bool enabled;
  final RuleMode mode;

  /// وقت الإرسال بالدقائق من منتصف الليل بتوقيت بغداد.
  final int sendAtMinutes;

  /// أيام الإرسال (1=الاثنين … 7=الأحد كما في DateTime.weekday).
  final Set<int> days;
  final int dedupeHours;
  final int maxDataAgeMinutes;

  /// تذكير الدين: أقل مبلغ يستحق التذكير.
  final double minDebt;

  /// تذكير ما بعد الانتهاء: كم يوماً بعده. 0 = لم يُحدَّد فلا يُولَّد شيء.
  final int afterDays;

  static const int maxAfterDays = 30;

  const RuleConfig({
    required this.id,
    required this.eventType,
    required this.templateKey,
    this.enabled = false,
    this.mode = RuleMode.review,
    this.sendAtMinutes = 10 * 60,
    this.days = const {1, 2, 3, 4, 6, 7},
    this.dedupeHours = 72,
    this.maxDataAgeMinutes = 720,
    this.minDebt = 0,
    this.afterDays = 0,
  });

  RuleConfig copyWith({
    bool? enabled,
    RuleMode? mode,
    int? sendAtMinutes,
    Set<int>? days,
    int? dedupeHours,
    int? maxDataAgeMinutes,
    double? minDebt,
    int? afterDays,
    String? templateKey,
  }) =>
      RuleConfig(
        id: id,
        eventType: eventType,
        templateKey: templateKey ?? this.templateKey,
        enabled: enabled ?? this.enabled,
        mode: mode ?? this.mode,
        sendAtMinutes: sendAtMinutes ?? this.sendAtMinutes,
        days: days ?? this.days,
        dedupeHours: dedupeHours ?? this.dedupeHours,
        maxDataAgeMinutes: maxDataAgeMinutes ?? this.maxDataAgeMinutes,
        minDebt: minDebt ?? this.minDebt,
        afterDays: afterDays ?? this.afterDays,
      );

  Map<String, dynamic> toJson() => {
        'id': id,
        'eventType': eventType,
        'templateKey': templateKey,
        'enabled': enabled,
        'mode': mode.name,
        'sendAtMinutes': sendAtMinutes,
        'days': (days.toList()..sort()),
        'dedupeHours': dedupeHours,
        'maxDataAgeMinutes': maxDataAgeMinutes,
        'minDebt': minDebt,
        if (afterDays > 0) 'afterDays': afterDays,
      };

  /// قراءة متسامحة: أي حقل ناقص أو تالف يرجع للقيمة الافتراضية الآمنة (متوقفة + مراجعة).
  static RuleConfig fromJson(Map<String, dynamic> j, {required String eventType}) {
    int i(Object? v, int d) => v is num ? v.toInt() : d;
    final days = <int>{
      for (final d in (j['days'] is List ? j['days'] as List : const []))
        if (d is num && d >= 1 && d <= 7) d.toInt()
    };
    return RuleConfig(
      id: '${j['id'] ?? 'r_$eventType'}',
      eventType: eventType,
      templateKey: '${j['templateKey'] ?? eventType}',
      enabled: j['enabled'] == true,
      mode: RuleMode.values.firstWhere((m) => m.name == j['mode'],
          orElse: () => RuleMode.review),
      sendAtMinutes: i(j['sendAtMinutes'], 600).clamp(0, 24 * 60 - 1),
      days: days.isEmpty ? const {1, 2, 3, 4, 6, 7} : days,
      dedupeHours: i(j['dedupeHours'], 72).clamp(1, 24 * 30),
      maxDataAgeMinutes: i(j['maxDataAgeMinutes'], 720).clamp(5, 7 * 24 * 60),
      minDebt: j['minDebt'] is num ? (j['minDebt'] as num).toDouble() : 0,
      afterDays: i(j['afterDays'], 0).clamp(0, maxAfterDays),
    );
  }
}

/// بيانات مشترك كما يقرأها المحرك (من التطبيق). لا حركات ولا أرشيف.
class SubscriberFacts {
  final String id, name, phone;
  final int revision;
  final DateTime sourceUpdatedAt;
  final DateTime? portalDataAsOf, expiresAt, promiseAt;

  /// بداية الاشتراك وسعره (للعرض في نص الرسالة فقط).
  final DateTime? startAt;
  final double price;

  /// دين الدورة الحالية فقط (المؤرشف منفصل ولا يدخل التذكير).
  final double currentDebt;

  /// الربط بالعميل المحلي مؤكد (معرّف/مستخدم) — شرط للرسائل المالية.
  final bool identityConfirmed;
  final Consent consent;
  final bool messagingStopped;

  const SubscriberFacts({
    required this.id,
    required this.revision,
    required this.sourceUpdatedAt,
    this.name = '',
    this.phone = '',
    this.portalDataAsOf,
    this.expiresAt,
    this.promiseAt,
    this.startAt,
    this.price = 0,
    this.currentDebt = 0,
    this.identityConfirmed = false,
    this.consent = Consent.unknown,
    this.messagingStopped = false,
  });
}

class Candidate {
  final OutgoingMessage message;
  final bool needsReview;

  /// يدوي فقط (موافقة غير محددة أو النوع غير موافق عليه): يُفتح واتساب بالنص للمراجعة،
  /// ولا يُرسل عبر السيرفر أبداً.
  final bool manualOnly;
  const Candidate(this.message, this.needsReview, {this.manualOnly = false});
}

class Skip {
  final String subscriberId, eventType, reason;
  const Skip(this.subscriberId, this.eventType, this.reason);
}

class CancelRequest {
  final String requestId, subscriberId, reason, sourceOpId;
  final List<String> eventTypes;
  const CancelRequest(
      this.requestId, this.subscriberId, this.eventTypes, this.reason, this.sourceOpId);
}

/// ناتج تقييم: رسائل مرشحة + أسباب الاستبعاد (للشفافية بالواجهة).
class Evaluation {
  final List<Candidate> candidates;
  final List<Skip> skipped;
  final List<Candidate> forecast;
  const Evaluation(this.candidates, this.skipped, [this.forecast = const []]);
}

typedef Renderer = String Function(String templateKey, SubscriberFacts f,
    {required int days, double amount, double remainingDebt});

/// أرقام عملية مؤكدة لرسالة تأكيد (تفعيل/تجديد/تمديد/تسديد/دين). null = غير معروف (لا صفر وهمي).
class OpFigures {
  final String eventType;
  final double amount;
  final double? paidAmount, subscriptionAmount, previousDebt, addedDebt;
  final bool unpaid;
  const OpFigures(this.eventType,
      {this.amount = 0,
      this.paidAmount,
      this.subscriptionAmount,
      this.previousDebt,
      this.addedDebt,
      this.unpaid = false});
}

/// يبني رسالة عملية بأرقامها. [missingData] = القالب يحتاج رقماً مالياً غير متوفر
/// (فالرسالة تروح للمراجعة اليدوية ولا تنرسل تلقائياً).
typedef OpRenderer = ({String text, bool missingData}) Function(
    String templateKey, SubscriberFacts f, OpFigures figures);

/// محرك القواعد (المرحلة الأولى: يعمل بالتطبيق). نقي بلا حالة — يُختبر مباشرة.
///
/// ضمانات:
/// - لا رسائل مالية بلا هوية مؤكدة، ولا لمشترك رافض أو موقف المراسلات أو بلا رقم صالح.
/// - لا تذكير دين لمسدِّد (الدين الحالي = 0)، ولا تذكير انتهاء لمن جدّد (المرساة = تاريخ الانتهاء،
///   فالتجديد يغيّر المرساة ويُلغى القديم بطلب الإلغاء).
/// - معرّف الحدث ثابت: نفس الحدث لا يُصدر مرتين، والحدث المُحاكى يُعد معالَجاً فلا يعود حقيقياً.
/// - رسائل العمليات المالية تُبنى بعد نجاح العملية فقط، ومفتاحها من معرّف العملية.
/// - الإرسال التلقائي متوقف افتراضياً: بدون [autoSend] كل الرسائل للمراجعة.
class RulesEngine {
  final Map<String, RuleConfig> rules; // حسب eventType
  final bool autoSend;
  final bool dryRun;
  final Renderer render;

  /// بناء رسائل العمليات بأرقامها المؤكدة (اختياري؛ بدونه تُبنى بـ [render]).
  final OpRenderer? renderOp;

  /// معرّفات الأحداث المعالَجة سابقاً (مرسلة أو محاكاة أو ملغاة يدوياً).
  final Set<String> handledEventIds;

  const RulesEngine({
    required this.rules,
    required this.render,
    this.renderOp,
    this.autoSend = false,
    this.dryRun = false,
    this.handledEventIds = const {},
  });

  static bool validPhone(String p) => RegExp(r'^9647\d{9}$').hasMatch(p);

  String? _blocker(SubscriberFacts f, String eventType) {
    if (f.messagingStopped) return 'messaging_stopped';
    if (f.consent.status == 'denied') return 'consent_denied';
    if (broadcastEventTypes.contains(eventType) && !f.consent.allowsAuto(eventType)) {
      return 'consent_required';
    }
    if (!validPhone(f.phone)) return 'invalid_phone';
    if (financialEventTypes.contains(eventType) && !f.identityConfirmed) {
      return 'identity_unconfirmed';
    }
    return null;
  }

  ({DateTime at, DateTime until})? _window(RuleConfig r, DateTime now, {bool sameDayOnly = false}) {
    final startToday = Baghdad.dayStartUtc(now);
    for (var d = 0; d < 8; d++) {
      final day = startToday.add(Duration(days: d));
      final wd = Baghdad.local(day).weekday;
      if (!r.days.contains(wd)) {
        if (sameDayOnly) return null;
        continue;
      }
      var at = day.add(Duration(minutes: r.sendAtMinutes));
      final endOfDay = day.add(const Duration(days: 1));
      if (at.isBefore(now)) {
        if (d == 0 && now.isBefore(endOfDay)) {
          at = now; // فات الوقت اليوم: الآن (ضمن نفس اليوم)
        } else {
          continue;
        }
      }
      return (at: at, until: endOfDay);
    }
    return null;
  }

  OutgoingMessage _msg(RuleConfig r, SubscriberFacts f, String eventId, String text,
      DateTime at, DateTime until) {
    final key = dryRun ? 'dry:$eventId' : eventId;
    return OutgoingMessage(
      idempotencyKey: key,
      subscriberId: f.id,
      phone: f.phone,
      text: text,
      eventType: r.eventType,
      ruleId: r.id,
      eventId: eventId,
      scheduledAt: at,
      expiresAt: until,
      sourceUpdatedAt: f.sourceUpdatedAt,
      subscriberRevision: f.revision,
      validationRequired: true,
      dryRun: dryRun,
      maxDataAgeMinutes: r.maxDataAgeMinutes,
      requiresPortalData: portalDependentEventTypes.contains(r.eventType),
    );
  }

  /// الأحداث الزمنية: الانتهاء (3 أيام، يوم، يوم الانتهاء، بعده) وتذكير الدين وموعد وعد التسديد.
  Evaluation evaluate(DateTime now, Iterable<SubscriberFacts> subs, {bool preview = false}) {
    final forecast = <Candidate>[];
    final out = <Candidate>[];
    final skipped = <Skip>[];
    void consider(SubscriberFacts f, String type, String anchor, int days,
        {bool sameDay = true, int ahead = 0}) {
      final r = rules[type];
      if (r == null || !r.enabled || r.mode == RuleMode.off) return;
      final eventId = '$type:${f.id}:$anchor';
      if (handledEventIds.contains(eventId)) {
        if (preview) skipped.add(Skip(f.id, type, 'already_handled'));
        return;
      }
      final b = _blocker(f, type);
      if (b != null) {
        skipped.add(Skip(f.id, type, b));
        return;
      }
      final portalAt = f.portalDataAsOf;
      if (portalDependentEventTypes.contains(type) &&
          (portalAt == null ||
              now.difference(portalAt) > Duration(minutes: r.maxDataAgeMinutes))) {
        skipped.add(Skip(f.id, type, 'stale_portal_data'));
        return;
      }
      final day = ahead == 0 ? now :
          Baghdad.dayStartUtc(now).add(Duration(days: ahead));
      final w = _window(r, day, sameDayOnly: sameDay);
      if (w == null) {
        skipped.add(Skip(f.id, type, 'outside_schedule'));
        return;
      }
      final deadline = const {'expiry3d','expiry1d','expiryDay'}.contains(type) && f.expiresAt != null && f.expiresAt!.isBefore(w.until)
          ? f.expiresAt! : w.until;
      if (!w.at.isBefore(deadline)) {
        skipped.add(Skip(f.id, type, 'outside_schedule'));
        return;
      }
      final text = render(r.templateKey, f, days: days, remainingDebt: f.currentDebt);
      (ahead == 0 ? out : forecast).add(_candidate(r, f, _msg(r, f, eventId, text, w.at, deadline)));
    }

    final missingExpiryRule = [
      for (final type in const ['expiry3d', 'expiry1d', 'expiryDay'])
        if (rules[type]?.enabled == true && rules[type]?.mode != RuleMode.off) type,
    ].firstOrNull;
    for (final f in subs) {
      final exp = f.expiresAt;
      if (exp != null && ReminderEligibility.expiry(
          expired: !exp.isAfter(now), nearEnd: true)) {
        final d = Baghdad.daysBetween(now, exp);
        final anchor = Baghdad.dayKey(exp); // التجديد يغيّر المرساة
        for (final (type, offset) in const [
          ('expiry3d', 3), ('expiry1d', 1), ('expiryDay', 0),
        ]) {
          final ahead = d - offset;
          if (ahead == 0 || (preview && ahead > 0 && ahead <= 7)) {
            consider(f, type, anchor, offset, ahead: ahead);
          }
        }
      } else if (exp == null && missingExpiryRule != null) {
        skipped.add(Skip(f.id, missingExpiryRule, 'no_expiry_date'));
      }
      final afterDays = rules['afterExpiry']?.afterDays ?? 0;
      if (exp != null && afterDays > 0 && !exp.isAfter(now)) {
        final ahead = afterDays - Baghdad.daysBetween(exp, now);
        if (ahead == 0 || (preview && ahead > 0 && ahead <= 7)) {
          // يوم غير مختار للإرسال يؤجله لأقرب يوم بدل إسقاطه.
          consider(f, 'afterExpiry', Baghdad.dayKey(exp), -afterDays,
              ahead: ahead, sameDay: false);
        }
      }
      if (f.currentDebt > 0) {
        final r = rules['debtReminder'];
        if (r != null && ReminderEligibility.debt(f.currentDebt, minimum: r.minDebt)) {
          final slot = now.millisecondsSinceEpoch ~/ (r.dedupeHours * 3600000);
          consider(f, 'debtReminder', 'w$slot', 0, sameDay: false);
        }
      }
      final p = f.promiseAt;
      if (p != null && f.currentDebt > 0 && Baghdad.daysBetween(now, p) == 0) {
        consider(f, 'promiseDue', Baghdad.dayKey(p), 0);
      }
    }
    return Evaluation(out, skipped, forecast);
  }

  /// بعد نجاح عملية مالية فعلاً: طلب إلغاء التذكيرات المعلّقة + رسالة تأكيد (إن كانت قاعدتها مفعّلة).
  /// [archived]: التسديد على دين مؤرشف — نوع مستقل ولا يُخلط بالدين الحالي.
  ({CancelRequest cancel, Candidate? confirm, Skip? skipped}) onPayment(
    SubscriberFacts f, {
    required String opId,
    required double amount,
    required DateTime now,
    bool archived = false,
  }) {
    final cancel = CancelRequest('cancel:pay:$opId', f.id,
        const ['debtReminder', 'promiseDue'], 'paid', opId);
    final type = archived
        ? 'archivedDebtPaid'
        : (f.currentDebt <= 0 ? 'debtPaid' : 'debtPartial');
    final m = _opMessage(f, type, opId, now, amount,
        OpFigures(type, amount: amount, paidAmount: amount, previousDebt: f.currentDebt + amount));
    return (cancel: cancel, confirm: m.c, skipped: m.s);
  }

  /// بعد نجاح تجديد/تمديد/تفعيل فعلاً: إلغاء تذكيرات الانتهاء المعلّقة + رسالة التأكيد.
  ({CancelRequest cancel, Candidate? confirm, Skip? skipped}) onRenewal(
    SubscriberFacts f, {
    required String opId,
    required DateTime now,
    String type = 'renewal', // renewal | extension | activation
    OpFigures? figures,
  }) {
    final cancel = CancelRequest('cancel:renew:$opId', f.id,
        const ['expiry3d', 'expiry1d', 'expiryDay', 'afterExpiry'], 'renewed', opId);
    // بلا أرقام عملية مؤكدة: المبلغ الواصل غير معروف (ما نخمّنه من الدين)
    final m = _opMessage(f, type, opId, now, 0, figures ?? OpFigures(type));
    return (cancel: cancel, confirm: m.c, skipped: m.s);
  }

  /// إضافة دين (بعد الحفظ فعلاً)، أو قطع/استئناف الخدمة بعد تأكيد البوابة.
  ({Candidate? c, Skip? s}) onOperation(SubscriberFacts f,
          {required String type,
          required String opId,
          required DateTime now,
          double amount = 0,
          OpFigures? figures}) =>
      _opMessage(f, type, opId, now, amount, figures ?? OpFigures(type, amount: amount));

  /// رسائل جماعية: عطل جماعي مؤكد (outage)، رجوع الخدمة (restored)، أو رسالة عامة (broadcast،
  /// للموافقين صراحةً فقط). [batchId] ثابت فلا تتكرر لنفس الحدث.
  Evaluation bulk(String type, String batchId, Iterable<SubscriberFacts> subs, DateTime now) {
    final out = <Candidate>[];
    final skipped = <Skip>[];
    for (final f in subs) {
      final m = _opMessage(f, type, batchId, now, 0);
      if (m.c != null) out.add(m.c!);
      if (m.s != null) skipped.add(m.s!);
    }
    return Evaluation(out, skipped);
  }

  ({Candidate? c, Skip? s}) _opMessage(SubscriberFacts f, String type, String opId,
      DateTime now, double amount, [OpFigures? figures]) {
    final r = rules[type];
    if (r == null || !r.enabled || r.mode == RuleMode.off) return (c: null, s: null);
    final eventId = '$type:${f.id}:$opId';
    if (handledEventIds.contains(eventId)) return (c: null, s: null);
    final b = _blocker(f, type);
    if (b != null) return (c: null, s: Skip(f.id, type, b));
    final op = renderOp;
    var missing = false;
    final String text;
    if (op != null) {
      final res = op(r.templateKey, f, figures ?? OpFigures(type, amount: amount));
      text = res.text;
      missing = res.missingData;
    } else {
      text = render(r.templateKey, f, days: 0, amount: amount, remainingDebt: f.currentDebt);
    }
    final c = _candidate(r, f, _msg(r, f, eventId, text, now, now.add(const Duration(hours: 24))));
    // بيانات مالية أساسية ناقصة: ما تنرسل تلقائياً أبداً — للمراجعة اليدوية فقط
    return (
      c: missing ? Candidate(c.message, true, manualOnly: c.manualOnly) : c,
      s: null
    );
  }

  Candidate _candidate(RuleConfig r, SubscriberFacts f, OutgoingMessage m) {
    final manual = !f.consent.allowsAuto(r.eventType);
    return Candidate(m, manual || !autoSend || r.mode == RuleMode.review, manualOnly: manual);
  }
}

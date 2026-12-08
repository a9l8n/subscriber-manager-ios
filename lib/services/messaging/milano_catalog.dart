import 'gateway_models.dart';
import 'official_templates.dart';
import 'payment_methods.dart';
import 'rules_engine.dart';
import 'template_engine.dart';

/// وصف نوع حدث واحد في مركز الواتساب الذكي.
class EventKind {
  final String type, label, group, hint;

  /// مفتاح القالب القديم بالإعدادات (messageTemplates) إن وُجد: نصّه المخصّص يبقى هو الافتراضي.
  final String? legacyKey;

  /// حدث زمني (يُقيَّم بالجدولة) أو حدث عملية (بعد نجاحها فعلاً).
  final bool timed;
  final String defaultText;
  const EventKind(this.type, this.label, this.group, this.hint, this.defaultText,
      {this.legacyKey, this.timed = false});
}

/// كتالوج الأحداث والقوالب الافتراضية. النصوص القديمة للمستخدم لا تُلمس: هنا قراءة فقط.
class MilanoCatalog {
  static const kinds = <EventKind>[
    EventKind('expiry3d', 'قبل الانتهاء بـ 3 أيام', 'الاشتراك',
        'يطلع قبل 3 أيام من تاريخ الانتهاء', OfficialTemplates.expiringSoon,
        legacyKey: 'expiryReminder', timed: true),
    EventKind('expiry1d', 'قبل الانتهاء بيوم', 'الاشتراك', 'يطلع قبل يوم واحد',
        OfficialTemplates.expiringSoon,
        legacyKey: 'expiryReminder', timed: true),
    EventKind('expiryDay', 'يوم الانتهاء', 'الاشتراك', 'يوم انتهاء الاشتراك نفسه',
        OfficialTemplates.expiringSoon,
        legacyKey: 'expiryReminder', timed: true),
    EventKind('afterExpiry', 'بعد الانتهاء', 'الاشتراك', 'بعد الانتهاء بعدد الأيام المحدد',
        OfficialTemplates.expired,
        legacyKey: 'expiryEnded', timed: true),
    EventKind('debtReminder', 'تذكير الدين', 'الديون', 'حسب أقل مبلغ وفترة منع التكرار',
        OfficialTemplates.debtReminder,
        legacyKey: 'debtReminder', timed: true),
    EventKind('promiseDue', 'موعد وعد التسديد', 'الديون', 'يوم الوعد المسجّل',
        OfficialTemplates.promiseDue,
        timed: true),
    EventKind('debtAdded', 'إضافة دين', 'الديون', 'بعد حفظ الدين فعلاً',
        OfficialTemplates.debtAdded,
        legacyKey: 'debtAdded'),
    EventKind('debtPartial', 'تسديد جزئي', 'الديون', 'بعد تسجيل الواصل والدين باقي',
        OfficialTemplates.debtPayment,
        legacyKey: 'debtPayment'),
    EventKind('debtPaid', 'تسديد كامل', 'الديون', 'بعد تصفير الدين الحالي',
        OfficialTemplates.debtPayment,
        legacyKey: 'debtPayment'),
    EventKind('archivedDebtPaid', 'تسديد دين مؤرشف', 'الديون',
        'دين دورة مغلقة — منفصل عن الدين الحالي', OfficialTemplates.archivedDebtPaid),
    EventKind('renewal', 'تجديد الاشتراك', 'العمليات', 'بعد ما يتقدم تاريخ الانتهاء فعلاً',
        OfficialTemplates.renewal,
        legacyKey: 'subscriptionRenewal'),
    EventKind('extension', 'تمديد', 'العمليات', 'بعد تمديد مؤكد', OfficialTemplates.extended,
        legacyKey: 'subscriptionExtension'),
    EventKind('activation', 'تفعيل جديد', 'العمليات', 'بعد تفعيل مؤكد',
        OfficialTemplates.activation,
        legacyKey: 'subscriptionActivation'),
    EventKind('serviceSuspended', 'قطع الخدمة', 'العمليات', 'بعد تأكيد البوابة',
        OfficialTemplates.suspended),
    EventKind('serviceResumed', 'رجوع الخدمة للمشترك', 'العمليات', 'بعد تأكيد البوابة',
        OfficialTemplates.resumed),
    EventKind('outage', 'عطل جماعي', 'عامة', 'عطل مؤكد فقط', OfficialTemplates.outage),
    EventKind('restored', 'انتهاء العطل', 'عامة', 'بعد رجوع الشبكة', OfficialTemplates.restored),
    EventKind('broadcast', 'رسالة عامة', 'عامة', 'للموافقين صراحةً على الرسائل العامة فقط',
        OfficialTemplates.broadcast),
  ];

  static final Map<String, EventKind> byType = {for (final k in kinds) k.type: k};

  static String label(String type) => byType[type]?.label ?? type;

  /// القواعد الافتراضية: كلها متوقفة وبوضع المراجعة (الإرسال التلقائي يُفعَّل يدوياً فقط).
  static Map<String, RuleConfig> defaultRules() => {
        for (final k in kinds)
          k.type: RuleConfig(
            id: 'r_${k.type}',
            eventType: k.type,
            templateKey: k.type,
            sendAtMinutes: k.type == 'debtReminder' ? 11 * 60 : 10 * 60,
            dedupeHours: k.type == 'debtReminder' ? 7 * 24 : 72,
            minDebt: k.type == 'debtReminder' ? 5000 : 0,
          )
      };

  /// أرقام بفواصل (35,000) وتاريخ yyyy/MM/dd بتوقيت بغداد — بدون بيانات لغة (يشتغل بأي عزلة).
  static String _n(num v) {
    final s = v.round().abs().toString();
    final b = StringBuffer(v < 0 ? '-' : '');
    for (var i = 0; i < s.length; i++) {
      if (i > 0 && (s.length - i) % 3 == 0) b.write(',');
      b.write(s[i]);
    }
    return b.toString();
  }

  static String _date(DateTime? utc) {
    if (utc == null) return '';
    final l = Baghdad.local(utc);
    String two(int n) => n.toString().padLeft(2, '0');
    return '${l.year}/${two(l.month)}/${two(l.day)}';
  }

  /// بناء نص رسالة لمشترك من نص قالب (نقي — بيانات المكتب وطرق الدفع تُمرَّر بـ [office]).
  /// نفس محرك التعبئة الموحّد للرسائل اليدوية: الشروط القديمة + {? ?} + إخفاء السطر الناقص.
  /// الأرقام غير المعروفة (null) تخفي سطرها بدل صفر وهمي.
  static String render(String template, SubscriberFacts f,
      {required int days,
      double amount = 0,
      double remainingDebt = 0,
      required Map<String, String> office,
      String? eventType,
      double? paidAmount,
      double? subscriptionAmount,
      double? previousDebt,
      double? addedDebt,
      bool unpaid = false}) {
    String opt(double? v) => v == null ? '' : _n(v);
    final price = subscriptionAmount ?? f.price;
    final vars = <String, String>{
      'name': f.name,
      'phone': f.phone,
      'startDate': _date(f.startAt),
      'endDate': _date(f.expiresAt),
      'days': days < 0 ? '0' : '$days',
      'remaining': days < 0 ? 'منتهي' : '$days يوم',
      'debt': _n(f.currentDebt),
      'remainingDebt': _n(remainingDebt),
      'amount': _n(amount),
      'subscriptionAmount': price > 0 ? _n(price) : '',
      'totalDebt': _n(f.currentDebt),
      'previousDebt': opt(previousDebt),
      'addedDebt': opt(addedDebt),
      'paidAmount': opt(paidAmount),
      'promiseDate': _date(f.promiseAt),
      'status': days < 0 ? 'منتهي' : 'فعال',
      'unpaid': unpaid ? _n(amount) : '0',
    };
    final values = {...office, ...vars};
    values['paymentMethods'] = eventType != null &&
            PaymentMethods.needed(eventType, totalDebt: f.currentDebt)
        ? PaymentMethods.block(office, template: template)
        : '';
    return TemplateEngine.fill(template,
        values: values, hasDebt: f.currentDebt > 0, unpaid: unpaid);
  }

  /// مشترك تجريبي لمعاينة القوالب (لا يمثل أي مشترك حقيقي).
  static SubscriberFacts sample(DateTime now) => SubscriberFacts(
        id: 'preview',
        revision: 1,
        sourceUpdatedAt: now,
        name: 'علي حسين',
        phone: '9647700000000',
        startAt: now.subtract(const Duration(days: 27)),
        expiresAt: now.add(const Duration(days: 3)),
        price: 35000,
        currentDebt: 15000,
        identityConfirmed: true,
        consent: const Consent(status: 'granted', types: consentableEventTypes),
      );
}

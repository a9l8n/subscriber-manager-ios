import 'gateway_models.dart';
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
  static const _office = '🏢 {officeName}\n📞 {officePhone}';
  static const _closed = '{?\n{officeClosedInstructions}?}';

  static const kinds = <EventKind>[
    EventKind('expiry3d', 'قبل الانتهاء بـ 3 أيام', 'الاشتراك',
        'يطلع قبل 3 أيام من تاريخ الانتهاء',
        'تحية طيبة عزيزي المشترك {name}\n\n📌 اشتراكك ينتهي بتاريخ {endDate}\n⏳ باقي {days} أيام\n\n'
            'لضمان استمرار الخدمة يرجى التجديد قبل الانتهاء.\n\n$_office$_closed\n\n'
            '[[💰 لديكم دين سابق قدره {debt} د.ع.]]',
        legacyKey: 'expiryReminder', timed: true),
    EventKind('expiry1d', 'قبل الانتهاء بيوم', 'الاشتراك', 'يطلع قبل يوم واحد',
        'تحية طيبة عزيزي المشترك {name}\n\n📌 اشتراكك ينتهي باچر {endDate}\n\n'
            'يرجى التجديد حتى ما تنقطع الخدمة.\n\n$_office$_closed\n\n'
            '[[💰 لديكم دين سابق قدره {debt} د.ع.]]',
        legacyKey: 'expiryReminder', timed: true),
    EventKind('expiryDay', 'يوم الانتهاء', 'الاشتراك', 'يوم انتهاء الاشتراك نفسه',
        'عزيزي المشترك {name}\n\n📌 اشتراكك ينتهي اليوم {endDate}\n\n'
            'يرجى التجديد بأقرب وقت.\n\n$_office$_closed\n\n'
            '[[💰 لديكم دين سابق قدره {debt} د.ع.]]',
        legacyKey: 'expiryReminder', timed: true),
    EventKind('afterExpiry', 'بعد الانتهاء', 'الاشتراك', 'اليوم التالي للانتهاء',
        'عزيزي المشترك {name}\n\nانتهى اشتراكك بتاريخ {endDate}.\n'
            'تكدر تجدد بأي وقت وترجع الخدمة مباشرة.\n\n$_office$_closed',
        timed: true),
    EventKind('debtReminder', 'تذكير الدين', 'الديون', 'حسب أقل مبلغ وفترة منع التكرار',
        'مرحباً {name}\n\n💰 نذكركم بمبلغ مستحق قدره {debt} د.ع\n'
            'نرجو التسديد بأقرب وقت.\n\n$_office$_closed',
        legacyKey: 'debtReminder', timed: true),
    EventKind('promiseDue', 'موعد وعد التسديد', 'الديون', 'يوم الوعد المسجّل',
        'مرحباً {name}\n\nحسب الاتفاق، اليوم موعد تسديد المبلغ المستحق {debt} د.ع.\n'
            'شكراً لالتزامكم.\n\n$_office$_closed',
        timed: true),
    EventKind('debtAdded', 'إضافة دين', 'الديون', 'بعد حفظ الدين فعلاً',
        'أسم المشترك : {name}\nتم اضافة مبلغ {amount} دينار الى الدين\n'
            'تاريخ الانتهاء : {endDate}\nالدين الكلي : {totalDebt} دينار',
        legacyKey: 'debtAdded'),
    EventKind('debtPartial', 'تسديد جزئي', 'الديون', 'بعد تسجيل الواصل والدين باقي',
        'أسم المشترك : {name}\nتم تسديد مبلغ {amount} دينار من الدين\n'
            'الدين الباقي : {remainingDebt} دينار',
        legacyKey: 'debtPayment'),
    EventKind('debtPaid', 'تسديد كامل', 'الديون', 'بعد تصفير الدين الحالي',
        'أسم المشترك : {name}\nتم تسديد مبلغ {amount} دينار\n'
            'شكراً لكم، ماكو دين باقي حالياً.',
        legacyKey: 'debtPayment'),
    EventKind('archivedDebtPaid', 'تسديد دين مؤرشف', 'الديون',
        'دين دورة مغلقة — منفصل عن الدين الحالي',
        'أسم المشترك : {name}\nتم تسديد مبلغ {amount} دينار من دين سابق مؤرشف.\nشكراً لكم.'),
    EventKind('renewal', 'تجديد الاشتراك', 'العمليات', 'بعد ما يتقدم تاريخ الانتهاء فعلاً',
        'أسم المشترك: {name}\nتم تجديد اشتراكك\nتاريخ الانتهاء: {endDate}\n'
            '((💰 الدين الكلي الباقي: {totalDebt} د.ع))',
        legacyKey: 'subscriptionRenewal'),
    EventKind('extension', 'تمديد', 'العمليات', 'بعد تمديد مؤكد',
        'أسم المشترك: {name}\nتم تمديد اشتراكك\nتاريخ الانتهاء الجديد: {endDate}'),
    EventKind('activation', 'تفعيل جديد', 'العمليات', 'بعد تفعيل مؤكد',
        'أهلاً {name}\nتم تفعيل اشتراكك\nتاريخ الانتهاء: {endDate}\n\n$_office'),
    EventKind('serviceSuspended', 'قطع الخدمة', 'العمليات', 'بعد تأكيد البوابة',
        'عزيزي المشترك {name}\nتم إيقاف الخدمة مؤقتاً.\nللاستفسار:\n$_office'),
    EventKind('serviceResumed', 'رجوع الخدمة للمشترك', 'العمليات', 'بعد تأكيد البوابة',
        'عزيزي المشترك {name}\nرجعت الخدمة تشتغل. شكراً لصبركم.'),
    EventKind('outage', 'عطل جماعي', 'عامة', 'عطل مؤكد فقط',
        'عزيزي المشترك {name}\nأكو عطل عام بالشبكة والفريق شغال على إصلاحه.\nنعتذر عن الإزعاج.'),
    EventKind('restored', 'انتهاء العطل', 'عامة', 'بعد رجوع الشبكة',
        'عزيزي المشترك {name}\nانتهى العطل ورجعت الخدمة. شكراً لصبركم.'),
    EventKind('broadcast', 'رسالة عامة', 'عامة', 'للموافقين صراحةً على الرسائل العامة فقط',
        'عزيزي المشترك {name}\n\n$_office'),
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

  /// بناء نص رسالة لمشترك من نص قالب (نقي — بيانات المكتب تُمرَّر).
  /// الشروط القديمة بمعناها الأصلي + الفقرات الاختيارية {? ?}.
  static String render(String template, SubscriberFacts f,
      {required int days,
      double amount = 0,
      double remainingDebt = 0,
      required Map<String, String> office}) {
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
      'subscriptionAmount': _n(f.price),
      'totalDebt': _n(f.currentDebt),
      'previousDebt': '0',
      'addedDebt': '0',
      'status': days < 0 ? 'منتهي' : 'فعال',
      'unpaid': '0',
    };
    final values = {...office, ...vars};
    var t = TemplateEngine.applyConditions(template,
        hasDebt: f.currentDebt > 0, unpaid: false, values: values);
    // سطر متغيره فارغ (مثل العنوان) يُحذف بدل ما يطلع فارغ
    values.forEach((k, v) {
      if (v.isEmpty) {
        t = t.split('\n').where((l) => !l.contains('{$k}')).join('\n');
      }
    });
    values.forEach((k, v) => t = t.replaceAll('{$k}', v));
    return t
        .split('\n')
        .map((l) => l.trimRight())
        .join('\n')
        .replaceAll(RegExp(r'\n{3,}'), '\n\n')
        .trim();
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

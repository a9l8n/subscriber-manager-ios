/// محرك قوالب الرسائل (بلا اعتماد على حالة التطبيق — يُختبر مباشرة).
///
/// الشروط القديمة بمعناها الأصلي حرفياً ولا يتغير سلوك أي قالب محفوظ:
/// - `[[..]]` يظهر إذا عليه دين.
/// - `<<..>>` يظهر إذا كان التفعيل بالدين.
/// - `((..))` يظهر إذا استُلم المبلغ وما زال عليه دين.
/// صيغة جديدة مستقلة للفقرات الاختيارية: `{? .. ?}` تظهر فقط إذا كل المتغيرات داخلها متوفرة
/// (مثل `{? 📍 {officeLocation} ?}`). القوالب القديمة لا تحتوي هذه الصيغة فلا يتأثر أي منها.
class TemplateEngine {
  const TemplateEngine._();

  /// كل المتغيرات المعروفة (القديمة + الجديدة).
  static const knownVars = <String>{
    'name', 'phone', 'startDate', 'endDate', 'days', 'remaining', 'debt',
    'remainingDebt', 'amount', 'subscriptionAmount', 'totalDebt',
    'previousDebt', 'addedDebt', 'status', 'unpaid', 'paidAmount', 'promiseDate',
    'officeName', 'officePhone', 'officeOpen', 'officeClose', 'officeHours',
    'officeAddress', 'officeLocation', 'officeClosedInstructions',
    'paymentMethods', 'mastercardNumber', 'mastercardName', 'zainCashNumber', 'zainCashName',
  };

  /// شرح عربي لكل متغير (يظهر بمحرر القوالب).
  static const varHelp = <String, String>{
    'name': 'اسم المشترك',
    'phone': 'رقم هاتف المشترك',
    'startDate': 'تاريخ التفعيل (بداية الاشتراك)',
    'endDate': 'تاريخ انتهاء الاشتراك',
    'days': 'عدد الأيام الباقية',
    'remaining': 'المدة المتبقية (مثلاً 12 يوم، أو منتهي)',
    'status': 'حالة الاشتراك (فعال / منتهي)',
    'subscriptionAmount': 'سعر الاشتراك الحقيقي',
    'paidAmount': 'المبلغ المستلم فعلاً بهذه العملية (صفر إذا بالدين أو تمديد مجاني)',
    'totalDebt': 'إجمالي الدين المتبقي بذمة المشترك بعد العملية',
    'debt': 'الدين الحالي (نفس قيمة إجمالي الدين — للقوالب القديمة)',
    'remainingDebt': 'الدين الباقي بعد التسديد (للقوالب القديمة)',
    'previousDebt': 'الدين قبل العملية',
    'addedDebt': 'المبلغ اللي انضاف للدين بهذه العملية',
    'amount': 'مبلغ العملية حسب نوعها (المضاف للدين، المسدَّد، سعر التجديد بالقوالب القديمة)',
    'unpaid': 'المبلغ غير المستلم بالتفعيل بالدين (مو المبلغ الواصل)',
    'promiseDate': 'تاريخ موعد التسديد المتفق عليه',
    'officeName': 'اسم المكتب',
    'officePhone': 'هاتف المكتب',
    'officeOpen': 'بداية الدوام',
    'officeClose': 'نهاية الدوام',
    'officeHours': 'أوقات الدوام',
    'officeAddress': 'عنوان المكتب',
    'officeLocation': 'رابط موقع المكتب على الخريطة',
    'officeClosedInstructions': 'تعليمات الدفع عند إغلاق المكتب',
    'paymentMethods': 'قسم طرق الدفع المفعّلة (يظهر بس عند وجود مستحقات أو حاجة للتجديد)',
    'mastercardNumber': 'معرّف/رقم استلام التحويل بماستر كارد',
    'mastercardName': 'اسم صاحب حساب ماستر كارد',
    'zainCashNumber': 'رقم محفظة زين كاش',
    'zainCashName': 'اسم صاحب محفظة زين كاش',
  };

  /// تعبئة كاملة موحّدة (للرسائل اليدوية والتلقائية): الشروط، ثم حذف أي سطر بيه متغير معروف
  /// قيمته غير متوفرة (لا صفر وهمي ولا متغير ظاهر)، ثم الاستبدال والتنظيف.
  static String fill(
    String template, {
    required Map<String, String> values,
    required bool hasDebt,
    required bool unpaid,
  }) {
    var t = applyConditions(template, hasDebt: hasDebt, unpaid: unpaid, values: values);
    t = t
        .split('\n')
        .where((line) => varsIn(line).every(
            (v) => !knownVars.contains(v) || (values[v] ?? '').trim().isNotEmpty))
        .join('\n');
    values.forEach((k, v) => t = t.replaceAll('{$k}', v));
    return t
        .split('\n')
        .map((l) => l.trimRight())
        .join('\n')
        .replaceAll(RegExp(r'\n{3,}'), '\n\n')
        .trim();
  }

  static final _varRe = RegExp(r'\{([A-Za-z_][A-Za-z0-9_]*)\}');
  static final _optionalRe = RegExp(r'\{\?(.*?)\?\}', dotAll: true);
  static final _debtBlockRe = RegExp(r'\[\[(.*?)\]\]', dotAll: true);
  static final _unpaidRe = RegExp(r'<<(.*?)>>', dotAll: true);
  static final _paidDebtRe = RegExp(r'\(\((.*?)\)\)', dotAll: true);

  static Set<String> varsIn(String text) =>
      {for (final m in _varRe.allMatches(text)) m.group(1)!};

  /// فحص القالب: متغيرات غير معروفة وأقواس شرطية غير متوازنة.
  static TemplateCheck check(String text) {
    final unknown = varsIn(text).difference(knownVars).toList()..sort();
    final issues = <String>[];
    void pair(String open, String close, String label) {
      final o = open.allMatches(text).length;
      final c = close.allMatches(text).length;
      if (o != c) issues.add('$label غير متوازن ($o فتح، $c غلق)');
    }

    pair('[[', ']]', '[[ ]]');
    pair('<<', '>>', '<< >>');
    pair('((', '))', '(( ))');
    pair('{?', '?}', '{? ?}');
    return TemplateCheck(unknown, issues);
  }

  /// يطبّق المقاطع الشرطية فقط (المتغيرات تُستبدل بعدها كما كان).
  /// [values]: قيم المتغيرات المتوفرة — تُستعمل فقط لصيغة `{? .. ?}` الجديدة.
  static String applyConditions(
    String text, {
    required bool hasDebt,
    required bool unpaid,
    required Map<String, String> values,
  }) {
    // الجديد أولاً: فقرة اختيارية تظهر فقط إذا كل متغيراتها متوفرة (وفقرة بلا متغيرات تظهر).
    var t = text.replaceAllMapped(_optionalRe, (m) {
      final body = m.group(1) ?? '';
      final ok = varsIn(body).every((v) => (values[v] ?? '').trim().isNotEmpty);
      return ok ? body : '';
    });
    // القديم بمعناه الأصلي حرفياً
    t = t.replaceAllMapped(_debtBlockRe, (m) => hasDebt ? (m.group(1) ?? '') : '');
    t = t.replaceAllMapped(_unpaidRe, (m) => unpaid ? (m.group(1) ?? '') : '');
    t = t.replaceAllMapped(
        _paidDebtRe, (m) => (!unpaid && hasDebt) ? (m.group(1) ?? '') : '');
    return t;
  }
}

class TemplateCheck {
  final List<String> unknownVars;
  final List<String> issues;
  const TemplateCheck(this.unknownVars, this.issues);
  bool get ok => unknownVars.isEmpty && issues.isEmpty;
}

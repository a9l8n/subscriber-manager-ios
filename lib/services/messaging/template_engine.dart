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
    'previousDebt', 'addedDebt', 'status', 'unpaid',
    'officeName', 'officePhone', 'officeOpen', 'officeClose', 'officeHours',
    'officeAddress', 'officeLocation', 'officeClosedInstructions',
  };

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

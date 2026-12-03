/// محرك قوالب الرسائل (بلا اعتماد على حالة التطبيق — يُختبر مباشرة).
///
/// التوافق مع القوالب القديمة:
/// - `<<..>>` يظهر إذا كان التفعيل بالدين، و`((..))` إذا استُلم المبلغ وما زال عليه دين — كما كان.
/// - `[[..]]` بمعناه القديم «يظهر إذا عليه دين» لأي مقطع بلا متغيرات أو فيه متغير غير اختياري.
/// - الجديد: مقطع `[[..]]` كل متغيراته من بيانات اختيارية (المكتب/الهاتف/تعليمات خارج الدوام)
///   يظهر فقط إذا كانت كلها متوفرة، بغض النظر عن الدين — لإخفاء الفقرات الناقصة.
/// النص الخارج عن المقاطع لا يتغيّر، وتخصيصات المستخدم لا تُعدَّل.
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

  /// متغيرات «اختيارية»: غيابها يخفي فقرتها بدل أن تظهر ناقصة.
  static const optionalVars = <String>{
    'phone', 'officeName', 'officePhone', 'officeOpen', 'officeClose',
    'officeHours', 'officeAddress', 'officeLocation', 'officeClosedInstructions',
  };

  static final _varRe = RegExp(r'\{([A-Za-z_][A-Za-z0-9_]*)\}');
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
    return TemplateCheck(unknown, issues);
  }

  /// يطبّق المقاطع الشرطية فقط (المتغيرات تُستبدل بعدها كما كان).
  /// [values]: قيم المتغيرات الاختيارية المتوفرة (فارغ = غير متوفر).
  static String applyConditions(
    String text, {
    required bool hasDebt,
    required bool unpaid,
    required Map<String, String> values,
  }) {
    var t = text.replaceAllMapped(_debtBlockRe, (m) {
      final body = m.group(1) ?? '';
      final vars = varsIn(body);
      final optionalOnly =
          vars.isNotEmpty && vars.every(optionalVars.contains);
      final show = optionalOnly
          ? vars.every((v) => (values[v] ?? '').trim().isNotEmpty)
          : hasDebt;
      return show ? body : '';
    });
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

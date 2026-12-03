import 'package:intl/intl.dart' hide TextDirection;

import 'app_state.dart';
import 'messaging/template_engine.dart';

/// قوالب رسائل واتساب: نصوص افتراضية + متغيرات + شروط، وكل قالب مربوط بمهمته.
///
/// الشروط داخل النص:
///  [[ ... ]]  يظهر فقط إذا كان على المشترك دين
///  << ... >>  يظهر فقط إذا كان التفعيل بالدين (لم يُستلم المبلغ)
///  (( ... ))  يظهر فقط إذا استُلم المبلغ ولا يزال عليه دين
class MessageTemplates {
  static const expiryReminder = 'expiryReminder';
  static const debtReminder = 'debtReminder';
  static const debtPayment = 'debtPayment';
  static const debtAdded = 'debtAdded';
  static const subscriptionRenewal = 'subscriptionRenewal';

  static const _officeBlock = '🏢 {officeName}\n'
      '📞 هاتف المكتب: {officePhone}\n'
      '🕘 أوقات الدوام: من الساعة {officeOpen} حتى {officeClose}\n'
      '📍 العنوان: {officeAddress}';

  static const defaults = <String, String>{
    expiryReminder: 'تحية طيبة عزيزي المشترك {name},\n\n'
        '📌 تذكير:\n'
        'تاريخ انتهاء الاشتراك: {endDate}\n\n'
        '⏳ المدة المتبقية:\n'
        '{days} يومًا\n\n'
        '🔔 لضمان استمرار الخدمة، يرجى إعادة تفعيل الاشتراك في أقرب وقت ممكن.\n\n'
        '$_officeBlock\n\n'
        '[[💰 ملاحظة: لديكم دين سابق مستحق قدره {debt} د.ع — يُرجى تسديده مع التجديد.]]',
    debtReminder: 'مرحباً {name}\n\n'
        '💰 نذكركم بأن لديكم مبلغ مستحق قدره: {debt} د.ع\n\n'
        '🙏 نرجو منكم تسديد المبلغ في أقرب وقت ممكن.\n\n'
        '✅ شكراً لتعاونكم معنا.\n\n'
        '🏢 {officeName}\n'
        '📞 هاتف المكتب: {officePhone}',
    debtPayment: 'أسم المشترك : {name}\n'
        'تم تسديد مبلغ {amount} دينار من الدين\n'
        'سعر الاشتراك الحالي : {subscriptionAmount} دينار\n'
        'تاريخ الاشتراك : {startDate}\n'
        'تاريخ الانتهاء : {endDate}\n'
        'المتبقي : {remaining}\n'
        'الدين الباقي : {remainingDebt} دينار',
    debtAdded: 'أسم المشترك : {name}\n'
        'تم اضافة مبلغ {amount} دينار الى الدين\n'
        'سعر الاشتراك الحالي : {subscriptionAmount} دينار\n'
        'تاريخ الاشتراك : {startDate}\n'
        'تاريخ الانتهاء : {endDate}\n'
        'المتبقي : {remaining}\n'
        'الدين الكلي : {totalDebt} دينار',
    subscriptionRenewal: 'أسم المشترك: {name}\n'
        'تم تجديد اشتراك بقيمة {amount} دينار\n'
        'تاريخ الاشتراك: {startDate}\n'
        'تاريخ الانتهاء: {endDate}\n'
        'الحالة: {status}\n'
        'المتبقي: {remaining}\n\n'
        '<<💰 الدين السابق: {previousDebt} د.ع\n'
        '➕ المضاف مع التفعيل: {addedDebt} د.ع\n'
        '📌 إجمالي الدين: {totalDebt} د.ع>>'
        '((💰 الدين الكلي الباقي: {totalDebt} د.ع))',
  };

  static const _commonVars =
      '{name} {phone} {startDate} {endDate} {days} {remaining} '
      '{debt} {amount} {subscriptionAmount} {totalDebt} {previousDebt} {addedDebt} {status} {unpaid}\n'
      'بيانات المكتب: {officeName} {officePhone} {officeOpen} {officeClose} '
      '{officeHours} {officeAddress} {officeLocation} {officeClosedInstructions}';

  /// يحوّل بيانات المكتب المكتوبة حرفياً بالقوالب القديمة إلى متغيرات
  static String upgrade(String text) => text
      .replaceAll('مكتب علي لخدمات الإنترنت الوطني', '{officeName}')
      .replaceAll('077000000000', '{officePhone}')
      .replaceAll('من الساعة 9 صباحًا حتى 12 ليلًا',
          'من الساعة {officeOpen} حتى {officeClose}')
      .replaceAll('[يرجى إدخال العنوان هنا]', '{officeAddress}');

  /// متغيرات بيانات المكتب من الإعدادات (تُستبدل تلقائياً بكل الرسائل)
  static const defaultOfficeClosedInstructions =
      'في حال كان المكتب مغلقاً، يرجى تسليم المبلغ حصراً إلى أسواق قاسم.';

  /// قيم بيانات المكتب الفعلية (مع القيم الاحتياطية) — تُستعمل للاستبدال ولإخفاء الفقرات الناقصة.
  static Map<String, String> officeValues() => _officeMap();

  static String applyOffice(String text) {
    final map = _officeMap();
    var t = text;
    // سطر متغيره فارغ (مثل الهاتف أو العنوان غير المدخل) يُحذف بدل أن يظهر فارغاً
    map.forEach((k, val) {
      if (val.isEmpty) {
        t = t
            .split('\n')
            .where((line) => !line.contains('{$k}'))
            .join('\n');
      }
    });
    map.forEach((k, val) => t = t.replaceAll('{$k}', val));
    return t;
  }

  static Map<String, String> _officeMap() {
    final st = AppState.i.settings;
    String v(String k) => '${st[k] ?? ''}'.trim();
    final open = v('officeOpen');
    final close = v('officeClose');
    final hours = open.isNotEmpty && close.isNotEmpty
        ? 'من $open إلى $close'
        : (open.isNotEmpty ? open : close);
    final map = <String, String>{
      'officeName': v('officeName').isEmpty
          ? 'سما بغداد للانترنت'
          : v('officeName'),
      'officePhone': v('officePhone').isEmpty ? '07709797317' : v('officePhone'),
      'officeOpen': open.isEmpty ? '1 ظهرًا' : open,
      'officeClose': close.isEmpty ? '7 عصرًا' : close,
      'officeHours': hours,
      'officeAddress': v('officeAddress').isEmpty
          ? 'قطاع 23 مقابل جامع مسلم ابن عقيل'
          : v('officeAddress'),
      'officeLocation': v('officeLocation'),
      // تعليمات التسديد خارج الدوام (البيانات المعتمدة من المستخدم كقيمة افتراضية)
      'officeClosedInstructions': v('officeClosedInstructions').isEmpty
          ? defaultOfficeClosedInstructions
          : v('officeClosedInstructions'),
    };
    return map;
  }

  /// نص المساعدة (المتغيرات والشروط) الظاهر في نافذة التعديل
  static String help(String key) {
    final cond = switch (key) {
      expiryReminder => '[[ ... ]] يظهر فقط إذا كان عليه دين',
      subscriptionRenewal =>
        '<< ... >> يظهر إذا كان التفعيل بالدين\n(( ... )) يظهر إذا استُلم المبلغ ولا يزال عليه دين',
      _ => '[[ ... ]] يظهر فقط إذا كان عليه دين',
    };
    return 'المتغيرات: $_commonVars\n$cond\n'
        '{? ... ?} فقرة اختيارية: تنخفي إذا أي متغير بيها ناقص (مثل الموقع أو تعليمات خارج الدوام).';
  }

  static String _n(num v) => NumberFormat('#,###', 'en').format(v);

  /// يبني نص الرسالة من قالب المستخدم (أو الافتراضي) مع استبدال المتغيرات والشروط
  static String render(
    String key, {
    required String name,
    String phone = '',
    required String startDate,
    required String endDate,
    required String remaining,
    int days = 0,
    double debt = 0,
    double amount = 0,
    double subscriptionAmount = 0,
    bool unpaid = false,
    // أرقام عملية الدين الفعلية (بعد الحفظ). إن لم تُمرَّر يُعتبر {totalDebt} = دين هذا المشترك.
    double? previousDebt,
    double? addedDebt,
    double? totalDebt,
  }) {
    final saved = AppState.i.settings['messageTemplates'];
    final custom = saved is Map ? '${saved[key] ?? ''}' : '';
    var t = upgrade(custom.trim().isNotEmpty ? custom : (defaults[key] ?? ''));

    // إعدادات الإخفاء تُطبَّق هنا مركزياً على كل الرسائل
    final st = AppState.i.settings;
    final timeRe = RegExp(
        r'\s*(?:AM|PM|am|pm|ص|م)?\s*\d{1,2}:\d{2}(?::\d{2})?\s*(?:AM|PM|am|pm|ص|م)?\s*');
    String noTime(String v) => st['hideTimeInWhatsApp'] == true
        ? v.replaceAll(RegExp(r'[()]'), ' ').replaceAll(timeRe, ' ').trim()
        : v;
    if (st['hideHoursInWhatsApp'] == true) {
      final m = RegExp(r'(\d+)\s*يوم').firstMatch(remaining);
      if (m != null) remaining = '${m.group(1)} يوم';
    }

    final vars = <String, String>{
      'name': name,
      'phone': phone,
      'startDate': noTime(startDate),
      'endDate': noTime(endDate),
      'days': days < 0 ? '0' : '$days',
      'remaining': remaining,
      'debt': _n(debt),
      'remainingDebt': _n(totalDebt ?? debt),
      'amount': _n(amount),
      'subscriptionAmount': _n(subscriptionAmount),
      // دين هذا المشترك (وليس مجموع ديون كل المشتركين)
      'totalDebt': _n(totalDebt ?? debt),
      'previousDebt': _n(previousDebt ?? 0),
      'addedDebt': _n(addedDebt ?? 0),
      'status': (days < 0 || remaining == 'منتهي') ? 'منتهي' : 'فعال',
      'unpaid': _n(unpaid ? amount : 0),
    };
    // الشروط: القديمة بمعناها الأصلي + الفقرات الاختيارية {? ?} حسب توفر البيانات
    t = TemplateEngine.applyConditions(t,
        hasDebt: debt > 0, unpaid: unpaid, values: {...officeValues(), ...vars});
    vars.forEach((k, v) => t = t.replaceAll('{$k}', v));
    t = applyOffice(t);
    // تنظيف الأسطر الفارغة الناتجة عن الشروط
    return t
        .split('\n')
        .map((l) => l.trimRight())
        .join('\n')
        .replaceAll(RegExp(r'\n{3,}'), '\n\n')
        .trim();
  }
}

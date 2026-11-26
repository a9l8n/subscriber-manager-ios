import 'package:intl/intl.dart' hide TextDirection;

import 'app_state.dart';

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

  static const defaults = <String, String>{
    expiryReminder: 'مرحباً {name}\n'
        'نذكّرك بأن اشتراكك ينتهي بتاريخ {endDate}\n'
        'المتبقي: {remaining}\n'
        '[[الدين السابق: {debt} د.ع]]\n'
        'نرجو التجديد، شكراً لك.',
    debtReminder: 'مرحباً {name}\n'
        'تذكير بتسديد الدين المستحق عليك.\n'
        'الدين الكلي: {debt} د.ع\n'
        'نرجو التسديد في أقرب وقت، شكراً لك.',
    debtPayment: 'اسم المشترك: {name}\n'
        'تم تسديد مبلغ {amount} د.ع من الدين.\n'
        'تاريخ الانتهاء: {endDate}\n'
        'المتبقي: {remaining}\n'
        'الدين الباقي: {debt} د.ع',
    debtAdded: 'مرحباً {name}\n'
        'تم إضافة مبلغ {amount} د.ع إلى الدين.\n'
        'سعر الاشتراك الحالي: {subscriptionAmount} د.ع\n'
        'تاريخ الاشتراك: {startDate}\n'
        'تاريخ الانتهاء: {endDate}\n'
        'المتبقي: {remaining}\n'
        'الدين الكلي: {debt} د.ع',
    subscriptionRenewal: 'مرحباً {name}\n'
        'تم تجديد اشتراكك.\n'
        'مبلغ الاشتراك: {subscriptionAmount} د.ع\n'
        'تاريخ الاشتراك: {startDate}\n'
        'تاريخ الانتهاء: {endDate}\n'
        '<<تم تسجيل المبلغ عليك ديناً.\nالدين الكلي: {debt} د.ع>>'
        '((تم استلام المبلغ.\nالدين الباقي: {debt} د.ع))\n'
        'شكراً لك.',
  };

  static const _commonVars =
      '{name} {phone} {startDate} {endDate} {days} {remaining} '
      '{debt} {amount} {subscriptionAmount} {totalDebt}\n'
      'بيانات المكتب: {officeName} {officePhone} {officeOpen} {officeClose} '
      '{officeHours} {officeAddress} {officeLocation}';

  /// متغيرات بيانات المكتب من الإعدادات (تُستبدل تلقائياً بكل الرسائل)
  static String applyOffice(String text) {
    final st = AppState.i.settings;
    String v(String k) => '${st[k] ?? ''}'.trim();
    final open = v('officeOpen');
    final close = v('officeClose');
    final hours = open.isNotEmpty && close.isNotEmpty
        ? 'من $open إلى $close'
        : (open.isNotEmpty ? open : close);
    final map = <String, String>{
      'officeName': v('officeName'),
      'officePhone': v('officePhone'),
      'officeOpen': open,
      'officeClose': close,
      'officeHours': hours,
      'officeAddress': v('officeAddress'),
      'officeLocation': v('officeLocation'),
    };
    var t = text;
    map.forEach((k, val) => t = t.replaceAll('{$k}', val));
    return t;
  }

  /// نص المساعدة (المتغيرات والشروط) الظاهر في نافذة التعديل
  static String help(String key) {
    final cond = switch (key) {
      expiryReminder => '[[ ... ]] يظهر فقط إذا كان عليه دين',
      subscriptionRenewal =>
        '<< ... >> يظهر إذا كان التفعيل بالدين\n(( ... )) يظهر إذا استُلم المبلغ ولا يزال عليه دين',
      _ => '[[ ... ]] يظهر فقط إذا كان عليه دين',
    };
    return 'المتغيرات: $_commonVars\n$cond';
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
  }) {
    final saved = AppState.i.settings['messageTemplates'];
    final custom = saved is Map ? '${saved[key] ?? ''}' : '';
    var t = custom.trim().isNotEmpty ? custom : (defaults[key] ?? '');

    String cond(RegExp re, bool show) =>
        t = t.replaceAllMapped(re, (m) => show ? (m.group(1) ?? '') : '');
    cond(RegExp(r'\[\[(.*?)\]\]', dotAll: true), debt > 0);
    cond(RegExp(r'<<(.*?)>>', dotAll: true), unpaid);
    cond(RegExp(r'\(\((.*?)\)\)', dotAll: true), !unpaid && debt > 0);

    final vars = <String, String>{
      'name': name,
      'phone': phone,
      'startDate': startDate,
      'endDate': endDate,
      'days': days < 0 ? '0' : '$days',
      'remaining': remaining,
      'debt': _n(debt),
      'remainingDebt': _n(debt),
      'amount': _n(amount),
      'subscriptionAmount': _n(subscriptionAmount),
      'totalDebt': _n(AppState.i.totalDebt),
    };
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

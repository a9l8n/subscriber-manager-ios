/// طرق الدفع (للعرض داخل الرسائل فقط — ما تنفّذ أي تحويل مالي).
///
/// تُحفظ بإعدادات التطبيق. لا أرقام افتراضية أو وهمية: الطريقة اللي رقمها فارغ ما تظهر.
/// ما نخزن CVV ولا رقم سري ولا بيانات دخول مصرفية — بس الرقم/المعرّف اللي يستلم عليه المكتب.
class PaymentMethods {
  const PaymentMethods._();

  // مفاتيح الإعدادات
  static const mcOn = 'payMastercardOn';
  static const mcNumber = 'payMastercardNumber';
  static const mcName = 'payMastercardName';
  static const zcOn = 'payZainCashOn';
  static const zcNumber = 'payZainCashNumber';
  static const zcName = 'payZainCashName';
  static const cashOn = 'payCashOn';

  static const settingKeys = [mcOn, mcNumber, mcName, zcOn, zcNumber, zcName, cashOn];

  /// متغيرات القوالب الخاصة بطرق الدفع (قيمها فارغة إذا الطريقة معطلة أو ناقصة).
  static const varNames = [
    'mastercardNumber',
    'mastercardName',
    'zainCashNumber',
    'zainCashName',
  ];

  static String _s(Map<String, dynamic> st, String k) => '${st[k] ?? ''}'.trim();
  static bool _on(Map<String, dynamic> st, String k) => st[k] != false;

  /// قيم متغيرات طرق الدفع من الإعدادات. الطريقة المعطلة أو اللي بلا رقم = قيم فارغة.
  /// [cash] = 'نعم' إذا الدفع النقدي بالمكتب مفعّل.
  static Map<String, String> values(Map<String, dynamic> st) {
    final mc = _on(st, mcOn) ? _s(st, mcNumber) : '';
    final zc = _on(st, zcOn) ? _s(st, zcNumber) : '';
    return {
      'mastercardNumber': mc,
      'mastercardName': mc.isEmpty ? '' : _s(st, mcName),
      'zainCashNumber': zc,
      'zainCashName': zc.isEmpty ? '' : _s(st, zcName),
      'payCash': _on(st, cashOn) ? 'نعم' : '',
    };
  }

  /// أنواع الرسائل اللي ما تعرض طرق الدفع أبداً (أعطال عامة، رجوع الخدمة، رسائل عامة…).
  static const _never = {
    'outage', 'restored', 'broadcast', 'notice', 'serviceSuspended', 'serviceResumed',
    'archivedDebtPaid',
  };

  /// أنواع تحتاج دفع/تجديد بطبيعتها (تذكير الدين، الوعد، إضافة دين، قرب/انتهاء الاشتراك).
  static const _always = {
    'expiryReminder', 'expiryEnded', 'expiry3d', 'expiry1d', 'expiryDay', 'afterExpiry',
    'debtReminder', 'promiseDue', 'debtAdded',
  };

  /// هل تظهر طرق الدفع بهذي الرسالة؟ البقية (تفعيل/تجديد/تمديد/تسديد) فقط إذا بقت مستحقات.
  static bool needed(String type, {required double totalDebt}) {
    if (_never.contains(type)) return false;
    if (_always.contains(type)) return true;
    return totalDebt > 0.5;
  }

  /// قسم «طرق الدفع المتاحة» حسب الطرق المفعّلة والمكتملة. فارغ إذا ماكو أي طريقة.
  /// تعليمات خارج الدوام وأوقات الدوام تنضاف بس إذا القالب نفسه ما يحتويها (بلا تكرار).
  static String block(Map<String, String> v, {required String template}) {
    final lines = <String>[];
    final mc = v['mastercardNumber'] ?? '';
    final zc = v['zainCashNumber'] ?? '';
    String who(String name) => name.isEmpty ? '' : ' ($name)';
    if (mc.isNotEmpty) lines.add('• ماستر كارد: $mc${who(v['mastercardName'] ?? '')}');
    if (zc.isNotEmpty) lines.add('• زين كاش: $zc${who(v['zainCashName'] ?? '')}');
    final cash = (v['payCash'] ?? '').isNotEmpty;
    if (cash) lines.add('• التسديد مباشرةً في المكتب.');
    if (lines.isEmpty) return '';
    final b = StringBuffer('💳 *طرق الدفع المتاحة:*\n')..write(lines.join('\n'));
    final closed = (v['officeClosedInstructions'] ?? '').trim();
    if (cash && closed.isNotEmpty && !template.contains('{officeClosedInstructions}')) {
      b.write('\n\n📌 $closed');
    }
    final hours = (v['officeHours'] ?? '').trim();
    if (hours.isNotEmpty && !template.contains('{officeHours}')) {
      b.write('\n\n🕐 أوقات الدوام: $hours');
    }
    return b.toString();
  }
}

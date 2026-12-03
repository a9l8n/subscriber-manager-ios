import 'package:intl/intl.dart' hide TextDirection;

import 'app_state.dart';
import 'messaging/official_templates.dart';
import 'messaging/payment_methods.dart';
import 'messaging/template_engine.dart';

/// قوالب رسائل واتساب: نصوص افتراضية + متغيرات + شروط، وكل قالب مربوط بمهمته.
///
/// الشروط داخل النص:
///  [[ ... ]]  يظهر فقط إذا كان على المشترك دين
///  << ... >>  يظهر فقط إذا كان التفعيل بالدين (لم يُستلم المبلغ)
///  (( ... ))  يظهر فقط إذا استُلم المبلغ ولا يزال عليه دين
class MessageTemplates {
  static const expiryReminder = 'expiryReminder';
  static const expiryEnded = 'expiryEnded';
  static const debtReminder = 'debtReminder';
  static const debtPayment = 'debtPayment';
  static const debtAdded = 'debtAdded';
  static const subscriptionRenewal = 'subscriptionRenewal';
  static const subscriptionExtension = 'subscriptionExtension';
  static const subscriptionActivation = 'subscriptionActivation';
  static const externalActivation = 'externalActivation';

  /// كل القوالب اليدوية بالترتيب المعروض بالإعدادات: (المفتاح، العنوان، متى تُستعمل).
  static const all = <(String, String, String)>[
    (subscriptionActivation, 'رسالة التفعيل', 'بعد تفعيل اشتراك'),
    (subscriptionRenewal, 'رسالة التجديد', 'بعد تجديد اشتراك منتهي'),
    (subscriptionExtension, 'رسالة التمديد', 'بعد تمديد اشتراك فعّال'),
    (externalActivation, 'رسالة التفعيل الخارجي', 'بعد تأكيد تفعيل من خارج التطبيق'),
    (debtPayment, 'رسالة تسديد الدين', 'بعد تسجيل دفعة من الدين'),
    (debtAdded, 'رسالة إضافة الدين', 'بعد إضافة دين على المشترك'),
    (debtReminder, 'رسالة تذكير الدين', 'من بطاقة الدين أو التذكيرات'),
    (expiryReminder, 'رسالة قرب انتهاء الاشتراك', 'جرس التذكير قبل الانتهاء'),
    (expiryEnded, 'رسالة انتهاء الاشتراك', 'جرس التذكير بعد الانتهاء'),
  ];

  /// القوالب الجديدة اللي كانت تستعمل قالباً أقدم: إذا المستخدم خصّص القديم ولم يخصّص الجديد،
  /// يبقى نصه المخصّص (لا يتغير شكل رسائله لمجرد التحديث).
  static const _fallbackKey = <String, String>{
    subscriptionExtension: subscriptionRenewal,
    subscriptionActivation: subscriptionRenewal,
    externalActivation: subscriptionRenewal,
    expiryEnded: expiryReminder,
  };

  static const _officeBlock = '🏢 {officeName}\n'
      '📞 هاتف المكتب: {officePhone}\n'
      '🕘 أوقات الدوام: من الساعة {officeOpen} حتى {officeClose}\n'
      '📍 العنوان: {officeAddress}';

  /// القوالب الافتراضية = القوالب الرسمية المعتمدة (مصدر واحد مع MILANO Connect).
  static final Map<String, String> defaults = {
    for (final k in all) k.$1: OfficialTemplates.byKey[k.$1] ?? '',
  };

  /// النصوص الافتراضية السابقة (قبل القوالب الرسمية) — للاستعادة واختبارات التوافق.
  static const legacyDefaults = <String, String>{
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

  /// نص القالب الفعلي: المخصّص، ثم المخصّص الأقدم المكافئ، ثم الرسمي.
  static String textFor(String key, [Map<String, dynamic>? settings]) {
    final st = settings ?? AppState.i.settings;
    final saved = st['messageTemplates'];
    String custom(String k) => saved is Map ? '${saved[k] ?? ''}'.trim() : '';
    var t = custom(key);
    final fb = _fallbackKey[key];
    if (t.isEmpty && fb != null) t = custom(fb);
    return upgrade(t.isNotEmpty ? t : (defaults[key] ?? OfficialTemplates.byKey[key] ?? ''));
  }

  /// يحوّل بيانات المكتب المكتوبة حرفياً بالقوالب القديمة إلى متغيرات
  static String upgrade(String text) => text
      .replaceAll('مكتب علي لخدمات الإنترنت الوطني', '{officeName}')
      .replaceAll('077000000000', '{officePhone}')
      .replaceAll('من الساعة 9 صباحًا حتى 12 ليلًا',
          'من الساعة {officeOpen} حتى {officeClose}')
      .replaceAll('[يرجى إدخال العنوان هنا]', '{officeAddress}');

  /// متغيرات بيانات المكتب من الإعدادات (تُستبدل تلقائياً بكل الرسائل)
  static const defaultOfficeClosedInstructions =
      'في حال كان المكتب مغلقاً، يرجى تسليم المبلغ حصراً إلى أسواق قاسم عند الدفع نقداً.';

  /// قيم بيانات المكتب الفعلية (مع القيم الاحتياطية) + قيم طرق الدفع — للاستبدال ولإخفاء الفقرات الناقصة.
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
        : open.isEmpty && close.isEmpty
            ? 'من الواحدة ظهراً إلى السابعة مساءً'
            : (open.isNotEmpty ? open : close);
    final map = <String, String>{
      'officeName': v('officeName').isEmpty
          ? 'سما بغداد للإنترنت'
          : v('officeName'),
      'officePhone': v('officePhone').isEmpty ? '07709797317' : v('officePhone'),
      'officeOpen': open.isEmpty ? 'الواحدة ظهراً' : open,
      'officeClose': close.isEmpty ? 'السابعة مساءً' : close,
      'officeHours': hours,
      'officeAddress': v('officeAddress').isEmpty
          ? 'قطاع 23 مقابل جامع مسلم ابن عقيل'
          : v('officeAddress'),
      'officeLocation': v('officeLocation'),
      // تعليمات التسديد خارج الدوام (البيانات المعتمدة من المستخدم كقيمة افتراضية)
      'officeClosedInstructions': v('officeClosedInstructions').isEmpty
          ? defaultOfficeClosedInstructions
          : v('officeClosedInstructions'),
      ...PaymentMethods.values(st),
    };
    return map;
  }

  /// نص المساعدة (المتغيرات والشروط) الظاهر في نافذة التعديل
  static String help(String key) {
    final cond = switch (key) {
      subscriptionRenewal || subscriptionActivation || externalActivation || subscriptionExtension =>
        '<< ... >> يظهر إذا كان التفعيل بالدين\n(( ... )) يظهر إذا استُلم المبلغ ولا يزال عليه دين',
      _ => '[[ ... ]] يظهر فقط إذا كان عليه دين',
    };
    final lines = [
      for (final e in TemplateEngine.varHelp.entries) '{${e.key}} — ${e.value}',
    ];
    return 'المتغيرات:\n${lines.join('\n')}\n\n$cond\n'
        '{? ... ?} فقرة اختيارية: تنخفي إذا أي متغير بيها ناقص (مثل طرق الدفع أو الموقع).\n'
        'السطر اللي متغيره غير متوفر ينخفي تلقائياً بدل ما يطلع صفر وهمي.';
  }

  static String _n(num v) => NumberFormat('#,###', 'en').format(v);
  static String _money(num v) => v.abs() < 0.5 ? '0' : _n(v);

  /// يبني نص الرسالة من قالب المستخدم (أو الرسمي) مع استبدال المتغيرات والشروط.
  /// [paidAmount]: المبلغ المستلم فعلاً بهذه العملية (null = غير معروف ← سطره ينخفي، بلا صفر وهمي).
  /// [eventType]: نوع الحدث لتحديد ظهور طرق الدفع (الافتراضي = مفتاح القالب).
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
    double? paidAmount,
    String? promiseDate,
    String? eventType,
    String? text,
  }) {
    // جرس «قرب الانتهاء» لمشترك منتهي فعلاً: رسالة الانتهاء بدل «قرب الانتهاء»
    var k = key;
    if (text == null && k == expiryReminder && (days < 0 || remaining == 'منتهي')) {
      k = expiryEnded;
    }
    final t = text == null ? textFor(k) : upgrade(text);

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

    final total = totalDebt ?? debt;
    final vars = <String, String>{
      'name': name,
      'phone': phone,
      'startDate': noTime(startDate),
      'endDate': noTime(endDate),
      'days': days < 0 ? '0' : '$days',
      'remaining': remaining,
      'debt': _money(debt),
      'remainingDebt': _money(total),
      'amount': _money(amount),
      'subscriptionAmount': subscriptionAmount > 0 ? _n(subscriptionAmount) : '',
      // دين هذا المشترك (وليس مجموع ديون كل المشتركين)
      'totalDebt': _money(total),
      'previousDebt': _money(previousDebt ?? 0),
      'addedDebt': _money(addedDebt ?? 0),
      'paidAmount': paidAmount == null ? '' : _money(paidAmount),
      'promiseDate': promiseDate ?? '',
      'status': (days < 0 || remaining == 'منتهي') ? 'منتهي' : 'فعال',
      'unpaid': _money(unpaid ? amount : 0),
    };
    final office = _officeMap();
    final values = <String, String>{...office, ...vars};
    values['paymentMethods'] = PaymentMethods.needed(eventType ?? k, totalDebt: total)
        ? PaymentMethods.block(office, template: t)
        : '';
    return TemplateEngine.fill(t, values: values, hasDebt: debt > 0, unpaid: unpaid);
  }

  /// معاينة نص قالب بمشترك تجريبي (أرقام واضحة: اشتراك 35,000، دين سابق 10,000).
  static String preview(String key, String text) {
    final paid = switch (key) {
      subscriptionActivation || subscriptionRenewal || subscriptionExtension || externalActivation =>
        35000.0,
      debtPayment => 20000.0,
      _ => null,
    };
    final total = switch (key) {
      debtPayment => 25000.0,
      debtAdded => 25000.0,
      subscriptionActivation || subscriptionRenewal || subscriptionExtension || externalActivation =>
        10000.0,
      _ => 45000.0,
    };
    final expired = key == expiryEnded;
    return render(key,
        text: text,
        name: 'علي حسين',
        startDate: '2026/12/01',
        endDate: '2027/01/01',
        remaining: expired ? 'منتهي' : '3 يوم',
        days: expired ? -1 : 3,
        debt: total,
        totalDebt: total,
        amount: key == debtAdded ? 15000.0 : (paid ?? 35000.0),
        subscriptionAmount: 35000,
        previousDebt: 10000,
        addedDebt: key == debtAdded ? 15000.0 : 0.0,
        paidAmount: paid,
        promiseDate: '2026/12/10');
  }

  // ───────── اعتماد القوالب الرسمية / الاستعادة ─────────

  /// نسخ احتياطية من القوالب المخصّصة (الأحدث أولاً، حد 5).
  static List<Map<String, dynamic>> backups([Map<String, dynamic>? settings]) {
    final v = (settings ?? AppState.i.settings)['messageTemplatesBackups'];
    return v is List
        ? [for (final e in v) if (e is Map) Map<String, dynamic>.from(e)]
        : <Map<String, dynamic>>[];
  }

  /// خطة الاعتماد (نقية، بلا حفظ): نسخة احتياطية من القوالب المخصّصة الحالية + قوالب فارغة
  /// (= الرسمية للكل). [extra]: بيانات إضافية تنحفظ مع النسخة (مثل قوالب MILANO النشطة).
  static ({List<Map<String, dynamic>> backups, Map<String, dynamic> templates}) planAdopt(
      Map<String, dynamic> settings,
      {Map<String, dynamic>? extra,
      DateTime? now}) {
    final saved = settings['messageTemplates'];
    final current = saved is Map ? Map<String, dynamic>.from(saved) : <String, dynamic>{};
    final list = backups(settings)
      ..insert(0, {
        'at': (now ?? DateTime.now()).toUtc().toIso8601String(),
        'templates': current,
        if (extra != null) ...extra,
      });
    return (backups: list.take(5).toList(), templates: <String, dynamic>{});
  }

  /// خطة الاستعادة (نقية): آخر نسخة محفوظة وما يتبقى من النسخ. null = ماكو نسخة.
  static ({
    Map<String, dynamic> backup,
    Map<String, dynamic> templates,
    List<Map<String, dynamic>> rest
  })? planRestore(Map<String, dynamic> settings) {
    final list = backups(settings);
    if (list.isEmpty) return null;
    final b = list.first;
    final t = b['templates'];
    return (
      backup: b,
      templates: t is Map ? Map<String, dynamic>.from(t) : <String, dynamic>{},
      rest: list.skip(1).toList(),
    );
  }

  /// يحفظ نسخة من القوالب المخصّصة الحالية ثم يعتمد القوالب الرسمية للكل.
  static Future<void> adoptOfficial({Map<String, dynamic>? extra}) async {
    final p = planAdopt(AppState.i.settings, extra: extra);
    await AppState.i.setSetting('messageTemplatesBackups', p.backups);
    await AppState.i.setSetting('messageTemplates', p.templates);
  }

  /// يرجّع آخر نسخة محفوظة قبل اعتماد القوالب الرسمية. يرجع النسخة أو null.
  static Future<Map<String, dynamic>?> restoreLastBackup() async {
    final p = planRestore(AppState.i.settings);
    if (p == null) return null;
    await AppState.i.setSetting('messageTemplates', p.templates);
    await AppState.i.setSetting('messageTemplatesBackups', p.rest);
    return p.backup;
  }

  /// يرجّع النصوص الافتراضية السابقة (قبل القوالب الرسمية) كقوالب مخصّصة — بعد حفظ نسخة.
  static Future<void> restorePreviousDefaults() async {
    await adoptOfficial();
    await AppState.i.setSetting('messageTemplates',
        <String, dynamic>{for (final e in legacyDefaults.entries) e.key: e.value});
  }
}

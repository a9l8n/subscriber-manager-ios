import 'package:material_ui/material_ui.dart';

class MessageTemplate {
  const MessageTemplate({
    required this.id,
    required this.title,
    required this.subtitle,
    required this.icon,
    required this.variables,
    required this.defaultText,
    this.conditions = '',
  });

  final String id;
  final String title;
  final String subtitle;
  final IconData icon;
  final List<String> variables;
  final String defaultText;
  final String conditions;
}

const messageTemplates = <MessageTemplate>[
  MessageTemplate(
    id: 'expiryReminder',
    title: 'رسالة تذكير انتهاء الاشتراك',
    subtitle: 'تذكير المشترك بموعد الانتهاء والمدة المتبقية',
    icon: Icons.message_outlined,
    variables: [
      '{name}',
      '{endDate}',
      '{days}',
      '{debt}',
      '{package}',
      '{officeName}',
      '{officePhone}',
      '{officeHours}',
      '{officeAddress}',
    ],
    conditions: 'ضع سطر الدين بين [[ و ]] ليظهر فقط إذا كان على المشترك دين. مثال: [[💰 لديكم دين سابق قدره {debt} د.ع]]',
    defaultText: 'تحية طيبة عزيزي {name}\n\n📌 تذكير:\nتاريخ انتهاء الاشتراك: {endDate}\nالمدة المتبقية: {days} يومًا\n\n🔔 لضمان استمرار الخدمة، يرجى إعادة تفعيل الاشتراك في أقرب وقت ممكن.\n\n🏢 {officeName}\n📞 هاتف المكتب: {officePhone}\n🕒 أوقات الدوام: {officeHours}\n📍 العنوان: {officeAddress}\n\n[[💰 ملاحظة: لديكم دين سابق مستحق قدره {debt} د.ع — يرجى تسديده مع التجديد.]]',
  ),
  MessageTemplate(
    id: 'debtReminder',
    title: 'رسالة تذكير الدين',
    subtitle: 'إرسال مبلغ الدين المتبقي للمشترك',
    icon: Icons.credit_card_outlined,
    variables: [
      '{name}',
      '{debt}',
      '{officeName}',
      '{officePhone}',
      '{officeHours}',
      '{officeAddress}',
    ],
    defaultText: 'مرحبًا {name}\n\n💰 نذكّركم بأن لديكم مبلغًا مستحقًا قدره {debt} د.ع.\nنرجو منكم تسديد المبلغ في أقرب وقت ممكن.\n\n✅ شكرًا لتعاونكم معنا.\n\n🏢 {officeName}\n📞 هاتف المكتب: {officePhone}\n🕒 أوقات الدوام: {officeHours}\n📍 العنوان: {officeAddress}',
  ),
  MessageTemplate(
    id: 'debtPayment',
    title: 'رسالة تسديد الدين',
    subtitle: 'تأكيد استلام دفعة وتوضيح الرصيد المتبقي',
    icon: Icons.check_circle_outline,
    variables: [
      '{name}',
      '{amount}',
      '{subscriptionAmount}',
      '{startDate}',
      '{endDate}',
      '{remaining}',
      '{remainingDebt}',
    ],
    defaultText: 'اسم المشترك: {name}\n\n✅ تم استلام دفعتك بمبلغ {amount} د.ع من الدين.\nسعر الاشتراك الحالي: {subscriptionAmount} د.ع\nتاريخ الاشتراك: {startDate}\nتاريخ الانتهاء: {endDate}\nالمتبقي من مدة الاشتراك: {remaining} يوم\nالدين الباقي: {remainingDebt} د.ع\n\nشكرًا لتسديدكم.',
  ),
  MessageTemplate(
    id: 'debtAdded',
    title: 'رسالة إضافة الدين',
    subtitle: 'إشعار المشترك بالمبلغ المضاف إلى حسابه',
    icon: Icons.add,
    variables: [
      '{name}',
      '{amount}',
      '{subscriptionAmount}',
      '{startDate}',
      '{endDate}',
      '{remaining}',
      '{totalDebt}',
    ],
    defaultText: 'اسم المشترك: {name}\n\nتمت إضافة مبلغ {amount} د.ع إلى الدين.\nسعر الاشتراك الحالي: {subscriptionAmount} د.ع\nتاريخ الاشتراك: {startDate}\nتاريخ الانتهاء: {endDate}\nالمتبقي من مدة الاشتراك: {remaining} يوم\nالدين الكلي: {totalDebt} د.ع',
  ),
  MessageTemplate(
    id: 'subscriptionRenewal',
    title: 'رسالة تجديد الاشتراك',
    subtitle: 'تأكيد التجديد مع عرض المبلغ وحالة الدين',
    icon: Icons.autorenew,
    variables: [
      '{name}',
      '{amount}',
      '{startDate}',
      '{endDate}',
      '{status}',
      '{remaining}',
      '{totalDebt}',
      '{unpaid}',
    ],
    conditions: 'المقطع بين << و >> يظهر إذا بقي مبلغ غير مسدد من التفعيل. والمقطع بين (( و )) يظهر إذا بقي دين كلي على المشترك.',
    defaultText: 'اسم المشترك: {name}\n\nتم تجديد اشتراكك بقيمة {amount} د.ع.\nتاريخ الاشتراك: {startDate}\nتاريخ الانتهاء: {endDate}\nالحالة: {status}\nالمتبقي من مدة الاشتراك: {remaining} يوم\n\n<<💰 غير المسدد من هذا التفعيل: {unpaid} د.ع>>\n((💰 الدين الكلي المتبقي: {totalDebt} د.ع))',
  ),
];

String renderMessageTemplate(
  String template,
  Map<String, String> values, {
  required double debt,
  required double unpaid,
}) {
  var result = template;
  result = _conditional(result, r'\[\[(.*?)\]\]', debt > 0);
  result = _conditional(result, r'<<(.*?)>>', unpaid > 0);
  result = _conditional(result, r'\(\((.*?)\)\)', debt > 0);
  for (final entry in values.entries) {
    result = result.replaceAll(entry.key, entry.value);
  }
  result = result.replaceAll(RegExp(r'\n[ \t]*\n[ \t]*\n+'), '\n\n');
  return result.trim();
}

String _conditional(String source, String pattern, bool include) =>
    source.replaceAllMapped(RegExp(pattern, dotAll: true), (match) {
      if (!include) return '';
      return match.group(1) ?? '';
    });

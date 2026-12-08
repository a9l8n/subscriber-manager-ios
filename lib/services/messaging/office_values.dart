import 'payment_methods.dart';

/// بيانات المكتب كما تدخل الرسائل: من الإعدادات مع القيم الاحتياطية المعتمدة.
/// دالة نقية يستعملها التطبيق والسيرفر حتى لا يختلف نص الرسالة بينهما.
class OfficeValues {
  const OfficeValues._();

  static const defaultClosedInstructions =
      'في حال كان المكتب مغلقاً، يرجى تسليم المبلغ حصراً إلى أسواق قاسم عند الدفع نقداً.';

  static Map<String, String> from(Map<String, dynamic> settings) {
    String v(String k) => '${settings[k] ?? ''}'.trim();
    final open = v('officeOpen');
    final close = v('officeClose');
    final hours = open.isNotEmpty && close.isNotEmpty
        ? 'من $open إلى $close'
        : open.isEmpty && close.isEmpty
            ? 'من الواحدة ظهراً إلى السابعة مساءً'
            : (open.isNotEmpty ? open : close);
    return <String, String>{
      'officeName':
          v('officeName').isEmpty ? 'سما بغداد للإنترنت' : v('officeName'),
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
          ? defaultClosedInstructions
          : v('officeClosedInstructions'),
      ...PaymentMethods.values(settings),
    };
  }
}

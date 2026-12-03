/// القوالب الرسمية المعتمدة (MILANO Smart Experience) — مصدر واحد للقوالب الافتراضية
/// للرسائل اليدوية (messageTemplates) والتلقائية (MILANO Connect).
///
/// المتغيرات المالية:
/// - `{subscriptionAmount}` سعر الاشتراك الحقيقي.
/// - `{paidAmount}` المبلغ المستلم فعلاً بهذه العملية (صفر بالدين أو التمديد المجاني).
/// - `{totalDebt}` إجمالي الدين الحالي المتبقي بعد العملية.
/// - `{amount}` مبلغ العملية حسب نوعها (المضاف للدين، المسدَّد…).
/// - `{paymentMethods}` قسم طرق الدفع المفعّلة (يظهر فقط عند وجود مستحقات أو حاجة للتجديد).
/// السطر اللي متغيره غير متوفر ينخفي بدل ما يطلع صفر وهمي أو متغير ظاهر.
class OfficialTemplates {
  const OfficialTemplates._();

  static const _footer = '{officeName}\nللاستفسار: {officePhone}';
  static const _pay = '{?{paymentMethods}?}';

  static const activation = 'تحية طيبة 🌹\n\n'
      'عزيزي المشترك {name}\n'
      'تم تفعيل اشتراكك بنجاح في خدمة الإنترنت.\n\n'
      '📅 تاريخ التفعيل: {startDate}\n'
      '📅 تاريخ الانتهاء: {endDate}\n\n'
      '▪️ مبلغ الاشتراك: {subscriptionAmount} د.ع\n'
      '▪️ المبلغ الواصل: {paidAmount} د.ع\n'
      '▪️ المبلغ المتبقي بذمتكم: {totalDebt} د.ع\n\n'
      '$_pay\n\n'
      'شكراً لاختياركم خدماتنا.\n\n'
      '$_footer';

  static const renewal = 'تحية طيبة 🌹\n\n'
      'عزيزي المشترك {name}\n'
      'تم تجديد اشتراكك بنجاح في خدمة الإنترنت.\n\n'
      '📅 تاريخ التفعيل: {startDate}\n'
      '📅 تاريخ الانتهاء: {endDate}\n\n'
      '▪️ مبلغ الاشتراك: {subscriptionAmount} د.ع\n'
      '▪️ المبلغ الواصل: {paidAmount} د.ع\n'
      '▪️ المبلغ المتبقي بذمتكم: {totalDebt} د.ع\n\n'
      '$_pay\n\n'
      'شكراً لثقتكم المستمرة بخدماتنا.\n\n'
      '$_footer';

  static const extended = 'تحية طيبة 🌹\n\n'
      'عزيزي المشترك {name}\n'
      'تم تمديد اشتراكك بنجاح في خدمة الإنترنت.\n\n'
      '📅 تاريخ التفعيل: {startDate}\n'
      '📅 تاريخ الانتهاء الجديد: {endDate}\n\n'
      '▪️ المبلغ الواصل: {paidAmount} د.ع\n'
      '▪️ المبلغ المتبقي بذمتكم: {totalDebt} د.ع\n\n'
      '$_pay\n\n'
      'شكراً لثقتكم المستمرة بخدماتنا.\n\n'
      '$_footer';

  static const debtPayment = 'تحية طيبة 🌹\n\n'
      'عزيزي المشترك {name}\n'
      'تم استلام مبلغ التسديد من المستحقات المالية بذمتكم.\n\n'
      '📅 تاريخ التفعيل: {startDate}\n'
      '📅 تاريخ الانتهاء: {endDate}\n\n'
      '▪️ المبلغ المستلم: {paidAmount} د.ع\n'
      '▪️ المبلغ المتبقي بذمتكم: {totalDebt} د.ع\n\n'
      '$_pay\n\n'
      'شكراً لحسن تعاونكم.\n\n'
      '$_footer';

  static const debtAdded = 'تحية طيبة 🌹\n\n'
      'عزيزي المشترك {name}\n'
      'نود إعلامكم بتفاصيل المستحقات المالية الخاصة باشتراككم.\n\n'
      '📅 تاريخ التفعيل: {startDate}\n'
      '📅 تاريخ الانتهاء: {endDate}\n\n'
      '▪️ المبلغ المضاف: {amount} د.ع\n'
      '▪️ إجمالي المبلغ المستحق: {totalDebt} د.ع\n\n'
      '$_pay\n\n'
      'شكراً لحسن تعاونكم.\n\n'
      '$_footer';

  static const expiringSoon = 'تحية طيبة 🌹\n\n'
      'عزيزي المشترك {name}\n'
      'نود تذكيركم بقرب انتهاء اشتراككم في خدمة الإنترنت.\n\n'
      '📅 تاريخ الانتهاء: {endDate}\n'
      '⏳ المدة المتبقية: {remaining}\n\n'
      'يرجى تجديد الاشتراك لتجنب انقطاع الخدمة.\n\n'
      '$_pay\n\n'
      'شكراً لثقتكم بخدماتنا.\n\n'
      '$_footer';

  static const expired = 'تحية طيبة 🌹\n\n'
      'عزيزي المشترك {name}\n'
      'نود إعلامكم بانتهاء اشتراككم في خدمة الإنترنت بتاريخ {endDate}.\n\n'
      'يرجى تجديد الاشتراك لاستمرار الاستفادة من خدماتنا.\n\n'
      '$_pay\n\n'
      'شكراً لحسن تعاونكم.\n\n'
      '$_footer';

  static const debtReminder = 'تحية طيبة 🌹\n\n'
      'عزيزي المشترك {name}\n'
      'نود تذكيركم بوجود مبلغ مستحق بذمتكم عن خدمة الإنترنت.\n\n'
      '▪️ المبلغ المستحق: {totalDebt} د.ع\n\n'
      'يرجى تسديد المبلغ المستحق في أقرب وقت ممكن.\n\n'
      '$_pay\n\n'
      'شكراً لحسن تعاونكم.\n\n'
      '$_footer';

  static const promiseDue = 'تحية طيبة 🌹\n\n'
      'عزيزي المشترك {name}\n'
      'نود تذكيركم بحلول موعد تسديد المستحقات المالية المتفق عليه.\n\n'
      '▪️ المبلغ المستحق: {totalDebt} د.ع\n'
      '📅 موعد التسديد: {promiseDate}\n\n'
      'يرجى تسديد المبلغ حسب الموعد المتفق عليه.\n\n'
      '$_pay\n\n'
      'شكراً لالتزامكم وحسن تعاونكم.\n\n'
      '$_footer';

  static const suspended = 'تحية طيبة 🌹\n\n'
      'عزيزي المشترك {name}\n'
      'نود إعلامكم بأنه تم إيقاف خدمة الإنترنت الخاصة باشتراككم.\n\n'
      'يرجى التواصل مع المكتب للاستفسار وإعادة الخدمة.\n\n'
      'شكراً لتفهمكم.\n\n'
      '$_footer';

  static const resumed = 'تحية طيبة 🌹\n\n'
      'عزيزي المشترك {name}\n'
      'تم استئناف خدمة الإنترنت الخاصة باشتراككم بنجاح.\n\n'
      '📅 تاريخ التفعيل: {startDate}\n'
      '📅 تاريخ الانتهاء: {endDate}\n\n'
      'شكراً لثقتكم بخدماتنا.\n\n'
      '$_footer';

  static const outage = 'تحية طيبة 🌹\n\n'
      'عزيزي المشترك {name}\n'
      'نود إعلامكم بوجود خلل يؤثر على خدمة الإنترنت، وتجري متابعة الحالة للعمل على استعادة الخدمة.\n\n'
      'نعتذر عن الإزعاج ونشكركم على تفهمكم.\n\n'
      '$_footer';

  static const restored = 'تحية طيبة 🌹\n\n'
      'عزيزي المشترك {name}\n'
      'نود إعلامكم بعودة خدمة الإنترنت بعد معالجة الخلل.\n\n'
      'نشكركم على صبركم وثقتكم المستمرة بخدماتنا.\n\n'
      '$_footer';

  static const archivedDebtPaid = 'تحية طيبة 🌹\n\n'
      'عزيزي المشترك {name}\n'
      'تم استلام مبلغ التسديد من مستحقات سابقة مؤرشفة بذمتكم.\n\n'
      '▪️ المبلغ المستلم: {paidAmount} د.ع\n\n'
      'شكراً لحسن تعاونكم.\n\n'
      '$_footer';

  static const broadcast = 'تحية طيبة 🌹\n\n'
      'عزيزي المشترك {name}\n\n'
      '$_footer';

  /// قالب رسمي لكل نوع حدث (MILANO) أو مفتاح قالب يدوي.
  static const byKey = <String, String>{
    // مفاتيح الرسائل اليدوية (messageTemplates)
    'expiryReminder': expiringSoon,
    'expiryEnded': expired,
    'debtReminder': debtReminder,
    'debtPayment': debtPayment,
    'debtAdded': debtAdded,
    'subscriptionRenewal': renewal,
    'subscriptionExtension': extended,
    'subscriptionActivation': activation,
    'externalActivation': activation,
    // أنواع أحداث MILANO Connect
    'expiry3d': expiringSoon,
    'expiry1d': expiringSoon,
    'expiryDay': expiringSoon,
    'afterExpiry': expired,
    'promiseDue': promiseDue,
    'debtPartial': debtPayment,
    'debtPaid': debtPayment,
    'archivedDebtPaid': archivedDebtPaid,
    'renewal': renewal,
    'extension': extended,
    'activation': activation,
    'serviceSuspended': suspended,
    'serviceResumed': resumed,
    'outage': outage,
    'restored': restored,
    'broadcast': broadcast,
  };
}

/// شرح أسباب حجز/استبعاد الرسائل بلغة واضحة + الإجراء الذي يصلّح السبب.
enum HoldFix {
  refreshData, // حدّث بيانات المشتركين من البوابة
  syncNow, // زامن مع السيرفر
  confirmIdentity, // راجع ربط هوية المشترك
  editPhone, // صحّح رقم الهاتف
  recordConsent, // سجّل موافقة المشترك
  resumeMessaging, // رجّع مراسلات المشترك
  editTemplate, // صلّح القالب
  reviewSchedule, // راجع أيام/وقت القاعدة
  none,
}

class HoldInfo {
  final String title, why;
  final HoldFix fix;
  const HoldInfo(this.title, this.why, this.fix);

  String get fixLabel => switch (fix) {
        HoldFix.refreshData => 'حدّث البيانات',
        HoldFix.syncNow => 'زامن هسه',
        HoldFix.confirmIdentity => 'راجع الربط',
        HoldFix.editPhone => 'صلّح الرقم',
        HoldFix.recordConsent => 'سجّل الموافقة',
        HoldFix.resumeMessaging => 'رجّع المراسلات',
        HoldFix.editTemplate => 'صلّح القالب',
        HoldFix.reviewSchedule => 'راجع القاعدة',
        HoldFix.none => '',
      };
}

class HoldReasons {
  /// كل أسباب الحجز بالعقد (من السيرفر) + أسباب الاستبعاد من محرك القواعد بالتطبيق.
  static const all = <String, HoldInfo>{
    'no_subscriber_data': HoldInfo('ماكو بيانات للمشترك بالسيرفر',
        'السيرفر ما استلم بيانات هذا المشترك بعد، فما يكدر يتأكد منها قبل الإرسال.', HoldFix.syncNow),
    'subscriber_changed': HoldInfo('بيانات المشترك تغيّرت',
        'الرسالة انبنت على نسخة أقدم من بيانات المشترك (تسديد أو تجديد أو تعديل). لازم تنبني من جديد.',
        HoldFix.syncNow),
    'stale_data': HoldInfo('آخر مزامنة قديمة',
        'آخر مزامنة للبيانات أقدم من الحد المسموح لهذي القاعدة، فالسيرفر وقّف الرسالة احتياطاً.',
        HoldFix.syncNow),
    'already_handled': HoldInfo('سبق التعامل مع التذكير',
        'التذكير له معرّف سبق التعامل معه في دورة الاشتراك الحالية.', HoldFix.none),
    'no_expiry_date': HoldInfo('تاريخ الانتهاء غير متوفر',
        'لا يمكن تحديد موعد التذكير قبل الحصول على تاريخ الاشتراك من البوابة.',
        HoldFix.refreshData),
    'stale_portal_data': HoldInfo('بيانات البوابة قديمة',
        'بيانات الاشتراك من البوابة أقدم من الحد المسموح (حتى لو المزامنة حديثة). حدّث من البوابة.',
        HoldFix.refreshData),
    'messaging_stopped': HoldInfo('المراسلات موقوفة لهذا المشترك',
        'انت موقف المراسلات لهذا المشترك من صفحته.', HoldFix.resumeMessaging),
    'consent_denied': HoldInfo('المشترك رافض أو لاغي موافقته',
        'المشترك ما يريد رسائل من النظام. ما ينرسل له شي إلا إذا رجع وافق.', HoldFix.recordConsent),
    'consent_required': HoldInfo('تحتاج موافقة المشترك',
        'موافقة المشترك غير مسجلة أو ما تشمل هذا النوع، فالرسالة تنرسل يدوياً فقط بعد مراجعتها.',
        HoldFix.recordConsent),
    'phone_mismatch': HoldInfo('الرقم ما يطابق',
        'رقم الرسالة يختلف عن رقم المشترك المزامن (يمكن تغيّر الرقم). ما تنرسل لرقم غلط.',
        HoldFix.editPhone),
    'validation_failed': HoldInfo('فشل التحقق',
        'السيرفر ما كدر يتحقق من حداثة البيانات قبل الإرسال.', HoldFix.syncNow),
    'identity_unconfirmed': HoldInfo('هوية المشترك غير مؤكدة',
        'المشترك مربوط بالاسم فقط أو أكثر من عميل، والرسائل المالية تحتاج ربط مؤكد.',
        HoldFix.confirmIdentity),
    'invalid_phone': HoldInfo('رقم غير صالح',
        'رقم الهاتف مفقود أو مو رقم عراقي صحيح (9647xxxxxxxxx).', HoldFix.editPhone),
    'outside_schedule': HoldInfo('خارج أيام الإرسال',
        'اليوم مو من أيام الإرسال المحددة لهذي القاعدة.', HoldFix.reviewSchedule),
    'template_invalid': HoldInfo('القالب بيه خطأ',
        'القالب يحتوي متغيرات غير معروفة أو أقواس غير مسكّرة.', HoldFix.editTemplate),
    'quiet_hours': HoldInfo('داخل ساعات الهدوء',
        'وقت القاعدة يطيح داخل ساعات الهدوء وما يلحق ينرسل قبل ما تنتهي صلاحية الرسالة.',
        HoldFix.reviewSchedule),
    'emergency_stop': HoldInfo('الإيقاف الطارئ مفعّل',
        'كل الإرسال موقوف لحد ما ترفع الإيقاف الطارئ بنفسك. الإلغاء والمزامنة يستمرون.',
        HoldFix.none),
  };

  static HoldInfo of(String? reason) =>
      all[reason] ??
      HoldInfo('محجوزة', reason == null || reason.isEmpty ? 'السبب غير معروف' : 'السبب: $reason',
          HoldFix.syncNow);
}

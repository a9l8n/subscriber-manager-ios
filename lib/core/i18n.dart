/// ترجمة خفيفة بتبديل مباشر (عربي/إنجليزي) بلا إعادة تشغيل.
///
/// المفتاح هو النص العربي نفسه؛ غياب الترجمة يعرض العربية كما هي (لا يكسر
/// شاشة). اللغة تُحفظ في تفضيلات الجهاز (`language`) ويقرؤها `WakeelApp`.
class Tr {
  Tr._();

  static String lang = 'ar';

  static bool get isEnglish => lang == 'en';

  static const supported = ['ar', 'en'];

  static String t(String ar) => isEnglish ? (_en[ar] ?? ar) : ar;

  /// أي نص عربي لم يُترجم بعد (للاختبارات ولمتابعة التغطية).
  static bool hasEnglish(String ar) => _en.containsKey(ar);

  static const Map<String, String> _en = {
    'أدخل عنوان السيرفر': 'Enter the server address',
    'إلغاء الجهاز': 'Revoke device',
    'إلغاء': 'Cancel',
    'إنشاء': 'Create',
    'اتصال': 'Connect',
    'اربط هذا الجهاز بالسيرفر المركزي': 'Link this device to the central server',
    'اسم المستخدم': 'Username',
    'اسم هذا الجهاز': 'This device name',
    'الأجهزة': 'Devices',
    'الجهاز مربوط بالسيرفر': 'Device is linked to the server',
    'الدور': 'Role',
    'السيرفر المركزي': 'Central server',
    'الشبكة المحلية أولاً ثم Tailscale، مفصولة بفاصلة':
        'Local network first, then Tailscale, comma separated',
    'النسخ الاحتياطي': 'Backups',
    'النسخة سليمة': 'Backup is intact',
    'النسخة غير مطابقة للبصمة': 'Backup does not match its fingerprint',
    'تحديث الآن': 'Refresh now',
    'تحقق': 'Verify',
    'تعذّر الوصول إلى السيرفر.': 'The server is unreachable.',
    'جهاز': 'Device',
    'حالة السيرفر': 'Server status',
    'دخول الوكيل': 'Agent sign-in',
    'رمز اقتران لجهاز جديد': 'Pairing code for a new device',
    'رمز اقتران': 'Pairing code',
    'رمز الاقتران': 'Pairing code',
    'سيُفصل هذا الجهاز عن السيرفر المركزي ولن تظهر بيانات حتى تعيد الاقتران. بياناتك القديمة على الجهاز تبقى محفوظة، ولا يعود التطبيق للعمل المحلي المستقل. المتابعة؟':
        'This device will be unlinked from the central server and no data will show until you pair again. Your old on-device data is kept, and the app does not go back to standalone local mode. Continue?',
    'عبارة التشفير (12 حرفاً فأكثر)': 'Encryption passphrase (12+ characters)',
    'عدد المشتركين': 'Subscribers',
    'عنوان السيرفر': 'Server address',
    'فصل الجهاز': 'Unlink device',
    'فصل هذا الجهاز': 'Unlink this device',
    'فصل': 'Unlink',
    'كلمة المرور': 'Password',
    'لا تُحفظ في أي مكان؛ بدونها لا تُستعاد النسخة':
        'Stored nowhere; without it the backup cannot be restored',
    'نسخة احتياطية الآن': 'Back up now',
    'نسخة احتياطية مشفّرة': 'Encrypted backup',
    'هذا الجهاز': 'This device',
    'يعمل': 'Running',
    'ملغى': 'Revoked',
    'السيرفر غير متاح: البيانات غير محدثة والعمليات المالية موقوفة':
        'Server unavailable: data is out of date and financial operations are paused',
    'آخر تحديث': 'Last updated',
    'اللغة': 'Language',
    'العربية': 'العربية',
    'English': 'English',
  };
}

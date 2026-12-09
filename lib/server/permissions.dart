/// صلاحيات وأدوار الـAPI المركزي.
///
/// القاعدة: الصلاحية تُفحص على السيرفر لكل طلب، والواجهة تُخفي/تُظهر فقط.
/// الدور يحدد المجموعة؛ ولا يمنح تسجيل الدخول ببيانات بوابة FTTH تلقائياً
/// صلاحيات السيرفر الكاملة لبقية الأجهزة.
library;

abstract final class Permission {
  static const serverAdmin = 'server.admin';
  static const financeRead = 'finance.read';
  static const financeWrite = 'finance.write';
  static const subscribersRead = 'subscribers.read';
  static const subscribersWrite = 'subscribers.write';
  static const messagingRead = 'messaging.read';
  static const messagingWrite = 'messaging.write';

  /// مراقبة طابور الواتساب وحالته (للمدير المخوّل فقط).
  static const messagingMonitor = 'messaging.monitor';

  /// عمليات التحكم بالطابور (إيقاف طارئ، إرسال/إعادة/إلغاء/جدولة). تُفحص على السيرفر.
  static const messagingControl = 'messaging.control';
  static const inventoryRead = 'inventory.read';
  static const inventoryWrite = 'inventory.write';

  /// تسجيل الجرد (مقترح بانتظار الاعتماد) — منفصلة عن اعتماد التسوية.
  static const inventoryCount = 'inventory.count';

  /// اعتماد/رفض تسوية فروقات الجرد وتطبيقها على الرصيد.
  static const inventoryAdjust = 'inventory.adjust';
  static const backupRun = 'backup.run';
  static const backupRestore = 'backup.restore';
  static const settingsRead = 'settings.read';
  static const settingsWrite = 'settings.write';

  static const all = <String>{
    serverAdmin,
    financeRead,
    financeWrite,
    subscribersRead,
    subscribersWrite,
    messagingRead,
    messagingWrite,
    messagingMonitor,
    messagingControl,
    inventoryRead,
    inventoryWrite,
    inventoryCount,
    inventoryAdjust,
    backupRun,
    backupRestore,
    settingsRead,
    settingsWrite,
  };
}

/// أدوار الأجهزة/الجلسات. `owner` تُمنح فقط بتسجيل دخول الوكيل عبر البوابة،
/// ولا يمكن الحصول عليها برمز اقتران. `partner` جهاز مقترن لمن يدير الوكالة مع
/// صاحبها: صلاحيات كاملة بهوية جهاز مستقلة، برمز ينشئه من يملك `server.admin`.
enum ApiRole {
  owner('owner'),
  partner('partner'),
  manager('manager'),
  employee('employee'),
  viewer('viewer');

  const ApiRole(this.wireName);

  final String wireName;

  static ApiRole? tryParse(String? value) {
    for (final role in values) {
      if (role.wireName == value) return role;
    }
    return null;
  }

  Set<String> get permissions => switch (this) {
        ApiRole.owner || ApiRole.partner => Permission.all,
        ApiRole.manager => const {
            Permission.financeRead,
            Permission.financeWrite,
            Permission.subscribersRead,
            Permission.subscribersWrite,
            Permission.messagingRead,
            Permission.messagingWrite,
            Permission.messagingMonitor,
            Permission.messagingControl,
            Permission.inventoryRead,
            Permission.inventoryWrite,
            Permission.inventoryCount,
            Permission.backupRun,
            Permission.settingsRead,
            Permission.settingsWrite,
          },
        ApiRole.employee => const {
            Permission.financeRead,
            Permission.financeWrite,
            Permission.subscribersRead,
            Permission.subscribersWrite,
            Permission.messagingRead,
            Permission.messagingWrite,
            Permission.inventoryRead,
          },
        ApiRole.viewer => const {
            Permission.financeRead,
            Permission.subscribersRead,
            Permission.messagingRead,
            Permission.inventoryRead,
            Permission.settingsRead,
          },
      };
}

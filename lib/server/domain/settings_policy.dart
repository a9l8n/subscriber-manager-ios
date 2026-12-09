import '../../data/import/legacy_field_policy.dart';

/// تصنيف حساسية مفاتيح الإعدادات التي يجوز أن يراها/يكتبها الـAPI المركزي.
///
/// القاعدة الافتراضية **فشل مغلق**: أي مفتاح غير مصنّف هنا لا يُعرض ولا يُكتب
/// (404)، حتى لا يتحول إعداد جديد إلى تسريب تلقائي. المفاتيح السرّية لا تُعرض
/// أبداً ولا تُكتب عبر هذا المسار، والمفاتيح الحساسة تتطلب صلاحية المالك.
enum SettingSensitivity { standard, sensitive, internal, secret }

abstract final class SettingsPolicy {
  /// أسرار معروفة بالاسم (نفس ما ينزعه التصدير والاستيراد) + أي مفتاح يشبه
  /// سرّاً وفق [LegacyFieldPolicy.isSecretKey].
  static const Set<String> secretKeys = {
    'googleRefreshToken',
    'portalPassword',
    'ftthPassword',
    'accessToken',
    'refreshToken',
    'googleClientId',
  };

  /// بيانات سحابية/جهازية لا تُدار من السيرفر المركزي.
  static const Set<String> internalKeys = {
    'appearanceLightDefaultV335',
    'auditCorrections',
    'cloudBackupGoogleDriveEnabled',
    'cloudBackupICloudEnabled',
    'debtIntents',
    'debtMergePolicy',
    'debtMigrationReport',
    'debtMigrationRuns',
    'debtOps',
    'debtPromises',
    'debtServiceExceptions',
    'deletedOpIds',
    'deletedOps',
    'diagHistory',
    'financeMergeConflicts',
    'ftthDebtBase',
    'ftthDebts',
    'ftthExpiresSnapshot',
    'ftthFatCache',
    'ftthHistory',
    'ftthInAppRenewals',
    'ftthOnlineSnapshot',
    'ftthPendingExternal',
    'ftthZoneCache',
    'notificationLog',
    'notifSeenToday',
    'notifSnapshot',
    'ownerLedger',
    'rebateMigV1',
    'reminderLog',
    'rxTried',
    'signalCache',
    'suspendedSubscriptionIds',
    'ticketSnapshot',
    'whatsappLog',
    'whatsappQueue',
    'zoneScanV',
  };

  /// بيانات شخصية/جهازية/شبكية حساسة: قراءتها أو كتابتها تتطلب صلاحية
  /// `server.admin` (المالك) فوق صلاحية الإعدادات العادية.
  static const Set<String> sensitiveKeys = {
    'cloudBackupGoogleEmail',
    'ftthDeviceInfo',
    'ftthDeviceKeys',
    'ftthDeviceSample',
    'ftthPartnerId',
    'officeLocation',
    'onuIp',
  };

  /// كل مفتاح معروف ومصرح بتصنيفه (المفاتيح الداخلية والسرّية ضمنها أيضاً).
  static const Set<String> knownKeys = {
    'accessToken',
    'agentDisplayName',
    'appBadge',
    'appearanceLightDefaultV335',
    'auditCorrections',
    'bottomNavOrder',
    'cloudBackupGoogleDriveEnabled',
    'cloudBackupGoogleEmail',
    'cloudBackupICloudEnabled',
    'customPlans',
    'debtIntents',
    'debtMergePolicy',
    'debtMigrationReport',
    'debtMigrationRuns',
    'debtOps',
    'debtOverdueDays',
    'debtPromises',
    'debtServiceExceptions',
    'defaultPlanPrice',
    'deletedOpIds',
    'deletedOps',
    'diagHistory',
    'faceIdLock',
    'faceIdLockMinutes',
    'fatAlertEnabled',
    'fatAlertThreshold',
    'favoriteSubscribers',
    'financeMergeConflicts',
    'ftthDebtBase',
    'ftthDebts',
    'ftthDeviceInfo',
    'ftthDeviceKeys',
    'ftthDeviceSample',
    'ftthExpiresSnapshot',
    'ftthFatCache',
    'ftthHistory',
    'ftthInAppRenewals',
    'ftthOnlineSnapshot',
    'ftthPartnerId',
    'ftthPassword',
    'ftthPendingExternal',
    'ftthZoneCache',
    'googleClientId',
    'googleRefreshToken',
    'hiddenPlans',
    'hideHoursInWhatsApp',
    'hideTimeInWhatsApp',
    'homeActions',
    'homeLayout',
    'localNotes',
    'messageTemplates',
    'mobileManualMessaging',
    'notificationLog',
    'notifSeenToday',
    'notifSnapshot',
    'notifTypes',
    'notifyDailyDebt',
    'notifyExpiringSoon',
    'notifyExpiry',
    'notifyOnDebt',
    'notifyOnPayment',
    'notifyOnRenewal',
    'officeAddress',
    'officeClose',
    'officeDays',
    'officeHolidays',
    'officeLocation',
    'officeLogo',
    'officeName',
    'officeOpen',
    'officePhone',
    'officeWhatsapp',
    'receiptFooter',
    'receiptOptions',
    'onuClass',
    'onuIp',
    'ownerLedger',
    'paymentSendWhatsApp',
    'portalPassword',
    'prices',
    'rebateMigV1',
    'rebatePerActivation',
    'rebatePerActivationIqd',
    'refreshToken',
    'reminderLog',
    'rxTried',
    'showDateTime',
    'showDebtOnCards',
    'showDebtReminderBadge',
    'showNanoSignal',
    'signalCache',
    'smartGroups',
    'smartRules',
    'smartSearchRoutes',
    'subscribersUi',
    'subscriptionPeriod',
    'suspendedSubscriptionIds',
    'themeAccent',
    'themeMode',
    'themeName',
    'ticketSnapshot',
    'whatsappAutomaticRemindersEnabled',
    'whatsappComputerEventsEnabled',
    'whatsappLog',
    'whatsappMode',
    'whatsappQueue',
    'zoneScanV',
  };

  /// أسماء قصيرة لا يلتقطها فحص المقاطع (مثل `devicePin` أو `cardPan`).
  static bool _extraSecret(String name) {
    final lower = name.toLowerCase();
    if (lower == 'pin' || lower == 'pan') return true;
    return name.endsWith('Pin') ||
        name.endsWith('Pan') ||
        lower.endsWith('_pin') ||
        lower.endsWith('-pin') ||
        lower.endsWith('_pan') ||
        lower.endsWith('-pan');
  }

  static SettingSensitivity classify(String key) {
    final name = key.trim();
    if (name.isEmpty) return SettingSensitivity.internal;
    if (secretKeys.contains(name) ||
        LegacyFieldPolicy.isSecretKey(name) ||
        _extraSecret(name)) {
      return SettingSensitivity.secret;
    }
    if (internalKeys.contains(name)) return SettingSensitivity.internal;
    if (sensitiveKeys.contains(name)) return SettingSensitivity.sensitive;
    if (knownKeys.contains(name)) return SettingSensitivity.standard;
    // غير مصنّف = لا يُعرض ولا يُكتب (فشل مغلق).
    return SettingSensitivity.internal;
  }
}

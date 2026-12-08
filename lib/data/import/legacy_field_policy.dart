/// سياسة الحقول عند الاستيراد:
/// - ما تملكه الأعمدة لا يُخزَّن ثانية في `legacy_unknown_fields`.
/// - الحقول غير المعروفة تُحفظ كما هي (JSON) في جدول مستقل ثابت.
/// - أي مفتاح يشبه سرّاً (كلمة مرور/رمز/بطاقة…) لا يُخزَّن ولا يُطبع أبداً.
class LegacyFieldPolicy {
  const LegacyFieldPolicy._();

  /// حقول الحركة المملوكة لأعمدة أو لممرات raw_json المصرّح بها.
  static const Set<String> transactionKnown = {
    'id', 'opId', 'type', 'amount', 'customerId', 'subId',
    'description', 'category', 'fundingAccount', 'archiveCycleId',
    'archiveSubject', 'priorDebtPayment', 'removed', 'rebateMonth',
    'workKind', 'workMonth', 'workRef', 'itemName', 'salePrice',
    'capitalPart', 'workExpenseCategory', 'workSubscriber',
    // ممرات ثابتة يقرأها المحرك من raw_json:
    'createdAt', 'date', 'timestamp', 'operationDate', 'time', 'note',
    'customerName',
  };

  static const Set<String> customerKnown = {
    'id', 'portalSubscriptionId', 'username', 'name', 'phone',
    'openingDebt', 'ledgerAdjust', 'ledgerV', 'debt', 'suspended',
  };

  static const Set<String> closedPeriodKnown = {
    'id', 'opId', 'month', 'cycleFrom', 'cycleTo', 'closedAt',
    'collected', 'expenses', 'portalFunding', 'activationCosts',
    'activations', 'activationsAmount', 'priorDebtCollected',
    'currentDebtCollected', 'rebateReceived', 'archivedDebtCollected',
    'netCashFlow', 'previousDebtCollected', 'subscriptionNetFlow',
    'ownerDue', 'ownerPaid', 'debtTotal', 'note', 'legacy',
    'uids', 'debtors', 'debts',
  };

  static const Set<String> debtOperationKnown = {'added'};

  static const Set<String> debtIntentKnown = {
    'id', 'amount', 'chargeNote', 'payNote', 'portalCost', 'paid',
    'status', 'reason', 'source', 'endBefore', 'confirmedAt', 'at',
    'updatedAt',
  };

  static const Set<String> ownerEntryKnown = {
    'id', 'kind', 'amount', 'date', 'note', 'voided', 'toCard', 'cashAffected',
  };

  static const Set<String> portalSubscriptionKnown = {
    'subscriptionId', 'customerId', 'username', 'status', 'expiresAt',
    'hasActiveSession', 'planName', 'syncedAt',
  };

  /// إعدادات لا تُستورد: أسرار أو إعدادات جهاز/سحابة.
  /// (نفس ما ينزعه التصدير الحالي + ما يمنعه فحص الأسرار.)
  static const Set<String> nonImportableSettings = {
    'googleRefreshToken',
    'cloudBackupGoogleEmail',
    'cloudBackupGoogleDriveEnabled',
    'cloudBackupICloudEnabled',
    'portalPassword',
    'ftthPassword',
    'accessToken',
    'refreshToken',
    'googleClientId',
  };

  static const List<String> _secretFragments = [
    'password', 'passwd', 'pwd', 'secret', 'token', 'apikey',
    'privatekey', 'cvv', 'cvc', 'cardnumber', 'cardholder', 'cardexpiry',
    'iban', 'otp', 'credential', 'keystore', 'authorization',
  ];

  /// فحص بالمحتوى (اسم المفتاح) لا بالامتداد. متحفظ: عند الشك لا يُخزَّن.
  static bool isSecretKey(String key) {
    final k = key.toLowerCase().replaceAll(RegExp(r'[^a-z0-9]'), '');
    if (k.isEmpty) return false;
    if (k == 'pin' || k == 'pan') return true;
    return _secretFragments.any(k.contains);
  }

  /// الحقول التي لا تُخزَّن في unknown fields لأنها مملوكة أو سرّية.
  static Map<String, Object?> extractUnknown(
    Map<String, dynamic> row, {
    required Set<String> known,
  }) {
    final out = <String, Object?>{};
    for (final entry in row.entries) {
      if (known.contains(entry.key)) continue;
      if (isSecretKey(entry.key)) continue;
      out[entry.key] = entry.value;
    }
    return out;
  }
}

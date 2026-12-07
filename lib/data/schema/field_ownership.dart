/// مالك كل حقل يقرأه المحرك المالي أو التطبيق.
///
/// القاعدة: لكل حقل مالك واحد فقط.
/// - `column`: عمود علائقي هو المصدر.
/// - `settingsKey`: مفتاح في جدول `settings`.
/// - `immutablePassthrough`: حقل قديم يُقرأ من `raw_json` الثابت (لا يُعدَّل أبداً)،
///   ومُدرَج هنا صراحةً واحداً واحداً. ليس مصدراً متغيراً ثانياً.
/// - `derived`: قيمة تُشتق من جداول أخرى (لا تُخزَّن مرتين).
/// - `auditOnly`: للتدقيق فقط، وممنوع أن يقرأه المحرك.
library;

enum OwnerKind { column, settingsKey, immutablePassthrough, derived, auditOnly }

class FieldOwner {
  final String entity;
  final String field;
  final String owner;
  final OwnerKind kind;
  final bool engineReads;

  const FieldOwner(
    this.entity,
    this.field,
    this.owner,
    this.kind, {
    this.engineReads = true,
  });

  String get key => '$entity.$field';
}

class FieldOwnership {
  const FieldOwnership._();

  static const List<FieldOwner> entries = [
    // ───────── المشتركون ─────────
    FieldOwner('subscriber', 'id', 'subscribers.id', OwnerKind.column),
    FieldOwner('subscriber', 'portalSubscriptionId',
        'subscribers.portal_subscription_id', OwnerKind.column),
    FieldOwner('subscriber', 'username', 'subscribers.username', OwnerKind.column),
    FieldOwner('subscriber', 'name', 'subscribers.name', OwnerKind.column),
    FieldOwner('subscriber', 'phone', 'subscribers.phone', OwnerKind.column),
    FieldOwner('subscriber', 'openingDebt', 'subscribers.opening_debt',
        OwnerKind.column),
    FieldOwner('subscriber', 'ledgerAdjust', 'subscribers.ledger_adjust',
        OwnerKind.column),
    FieldOwner('subscriber', 'ledgerV', 'subscribers.ledger_version',
        OwnerKind.column),
    FieldOwner('subscriber', 'debt', 'subscribers.legacy_debt',
        OwnerKind.column),
    FieldOwner('subscriber', 'raw_json', 'audit:subscribers.raw_json',
        OwnerKind.auditOnly, engineReads: false),

    // ───────── الحركات المالية (المصدر الوحيد للمبالغ) ─────────
    FieldOwner('transaction', 'id', 'transactions.id', OwnerKind.column),
    FieldOwner('transaction', 'opId', 'transactions.op_id', OwnerKind.column),
    FieldOwner('transaction', 'type', 'transactions.raw_type',
        OwnerKind.column),
    FieldOwner('transaction', 'amount', 'transactions.amount',
        OwnerKind.column),
    FieldOwner('transaction', 'customerId', 'transactions.subscriber_id',
        OwnerKind.column),
    FieldOwner('transaction', 'subId', 'transactions.portal_subscription_id',
        OwnerKind.column),
    // القيمة الأصلية هي المصدر (لأن المحرك يجرّب عدة مفاتيح تاريخ بالترتيب)؛
    // عمود occurred_at_raw مشتق للفهرسة فقط.
    FieldOwner('transaction', 'createdAt', 'raw_json#createdAt',
        OwnerKind.immutablePassthrough),
    FieldOwner('transaction', 'date', 'raw_json#date',
        OwnerKind.immutablePassthrough),
    FieldOwner('transaction', 'timestamp', 'raw_json#timestamp',
        OwnerKind.immutablePassthrough),
    FieldOwner('transaction', 'operationDate', 'raw_json#operationDate',
        OwnerKind.immutablePassthrough),
    FieldOwner('transaction', 'time', 'raw_json#time',
        OwnerKind.immutablePassthrough),
    FieldOwner('transaction', 'description', 'transactions.description',
        OwnerKind.column),
    FieldOwner('transaction', 'note', 'raw_json#note',
        OwnerKind.immutablePassthrough),
    FieldOwner('transaction', 'customerName', 'raw_json#customerName',
        OwnerKind.immutablePassthrough),
    FieldOwner('transaction', 'category', 'transactions.category',
        OwnerKind.column),
    FieldOwner('transaction', 'archiveCycleId',
        'transactions.archive_cycle_id', OwnerKind.column),
    FieldOwner('transaction', 'archiveSubject',
        'transactions.archive_subject', OwnerKind.column),
    FieldOwner('transaction', 'rebateMonth', 'transactions.rebate_month',
        OwnerKind.column),
    FieldOwner('transaction', 'fundingAccount',
        'transactions.funding_account', OwnerKind.column),
    FieldOwner('transaction', 'priorDebtPayment',
        'transactions.prior_debt_payment', OwnerKind.column),
    FieldOwner('transaction', 'removed', 'transactions.removed',
        OwnerKind.column),
    FieldOwner('transaction', 'workKind', 'transactions.work_kind',
        OwnerKind.column),
    FieldOwner('transaction', 'workRef', 'transactions.work_ref',
        OwnerKind.column),
    FieldOwner('transaction', 'workMonth', 'transactions.work_month',
        OwnerKind.column),
    FieldOwner('transaction', 'salePrice', 'transactions.sale_price',
        OwnerKind.column),
    FieldOwner('transaction', 'capitalPart', 'transactions.capital_part',
        OwnerKind.column),
    FieldOwner('transaction', 'workExpenseCategory',
        'transactions.work_expense_category', OwnerKind.column),
    FieldOwner('transaction', 'workSubscriber',
        'transactions.work_subscriber', OwnerKind.column),
    FieldOwner('transaction', 'itemName', 'transactions.item_name',
        OwnerKind.column),
    FieldOwner('transaction', 'raw_json', 'audit:transactions.raw_json',
        OwnerKind.auditOnly, engineReads: false),

    // ───────── مبالغ مشتقة: لا تُخزَّن مرتين ─────────
    FieldOwner('derived', 'subscriberDebt', 'derived:DebtLedger من الحركات',
        OwnerKind.derived),
    FieldOwner('derived', 'totalDebt', 'derived:مجموع أرصدة المشتركين',
        OwnerKind.derived),
    FieldOwner('derived', 'cycleSummary', 'derived:FinanceEngine.summarize',
        OwnerKind.derived),

    // ───────── الإعدادات التي يقرأها المحرك ─────────
    FieldOwner('settings', 'ftthHistory', 'derived:transactions(source=portal)',
        OwnerKind.derived),
    FieldOwner('settings', 'ftthDebts', 'derived:debt_mirror للتوافق',
        OwnerKind.derived),
    FieldOwner('settings', 'ftthDebtBase', 'debt_basis.subscription_id',
        OwnerKind.column),
    FieldOwner('settings', 'debtMergePolicy',
        'debt_merge_policy.subscription_id', OwnerKind.column),
    FieldOwner('settings', 'deletedOps', 'deleted_operations.row_uid',
        OwnerKind.column),
    FieldOwner('settings', 'deletedOpIds', 'deleted_operation_ids.value',
        OwnerKind.column),
    FieldOwner('settings', 'debtIntents', 'debt_intents.op_id',
        OwnerKind.column),
    FieldOwner('settings', 'debtOps', 'debt_operations.op_key',
        OwnerKind.column),
    FieldOwner('settings', 'debtServiceExceptions',
        'debt_service_exceptions.exception_key', OwnerKind.column),
    FieldOwner('settings', 'ownerLedger', 'owner_entries.id',
        OwnerKind.column),
    FieldOwner('settings', 'ftthInAppRenewals',
        'app_documents[ftthInAppRenewals]', OwnerKind.settingsKey),
    FieldOwner('settings', 'ftthExpiresSnapshot',
        'app_documents[ftthExpiresSnapshot]', OwnerKind.settingsKey),
    FieldOwner('portal', 'subscriptionId',
        'portal_subscriptions.subscription_id', OwnerKind.column),
    FieldOwner('settings', 'signalCache', 'ont_readings + ont_latest',
        OwnerKind.derived),
    FieldOwner('settings', 'notificationLog', 'notification_log',
        OwnerKind.column),
    FieldOwner('settings', 'ticketSnapshot', 'settings.ticketSnapshot',
        OwnerKind.settingsKey),
    FieldOwner('settings', 'prices', 'settings.prices', OwnerKind.settingsKey),
    FieldOwner('settings', 'messageTemplates', 'settings.messageTemplates',
        OwnerKind.settingsKey),
    FieldOwner('settings', 'themeMode', 'settings.themeMode',
        OwnerKind.settingsKey),
    FieldOwner('settings', 'faceIdLock', 'settings.faceIdLock',
        OwnerKind.settingsKey),

    // ───────── المجالات غير المالية (M7) ─────────
    FieldOwner('whatsapp', 'consentStatus', 'wa_consents.status',
        OwnerKind.column),
    FieldOwner('whatsapp', 'outboxStatus', 'wa_outbox.status',
        OwnerKind.column),
    FieldOwner('whatsapp', 'emergencyStop', 'wa_state[emergency_stop]',
        OwnerKind.settingsKey),
    FieldOwner('whatsapp', 'payload', 'wa_outbox.payload_json',
        OwnerKind.column),
    FieldOwner('ont', 'rxPower', 'ont_readings.rx_power', OwnerKind.column),
    FieldOwner('ont', 'validity', 'ont_readings.valid', OwnerKind.column),
    FieldOwner('ont', 'readAt', 'ont_readings.read_at', OwnerKind.column),
    FieldOwner('ont', 'deviceKey', 'ont_latest.device_key', OwnerKind.column),
    FieldOwner('notification', 'eventKey', 'notification_log.event_key',
        OwnerKind.column),
    FieldOwner('notification', 'state', 'notification_log.state',
        OwnerKind.column),
    FieldOwner('network', 'fatId', 'subscriber_network.fat_id',
        OwnerKind.column),
    FieldOwner('network', 'revision', 'subscriber_network.revision',
        OwnerKind.column),
  ];

  static List<String> validate() {
    final problems = <String>[];
    final seen = <String>{};
    for (final entry in entries) {
      if (!seen.add(entry.key)) problems.add('حقل مملوك أكثر من مرة: ${entry.key}');
      if (entry.owner.trim().isEmpty) problems.add('حقل بلا مالك: ${entry.key}');
      if (entry.kind == OwnerKind.auditOnly && entry.engineReads) {
        problems.add('raw_json مصدر قراءة للمحرك: ${entry.key}');
      }
      if (entry.kind == OwnerKind.immutablePassthrough &&
          !entry.owner.startsWith('raw_json#')) {
        problems.add('passthrough بلا مسار صريح من raw_json: ${entry.key}');
      }
      if (entry.kind == OwnerKind.column &&
          entry.owner.startsWith('raw_json')) {
        problems.add('عمود يشير إلى raw_json: ${entry.key}');
      }
    }
    return problems;
  }

  static FieldOwner? ownerOf(String entity, String field) {
    for (final entry in entries) {
      if (entry.entity == entity && entry.field == field) return entry;
    }
    return null;
  }
}

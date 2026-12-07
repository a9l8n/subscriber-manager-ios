import 'db_row.dart';

/// صف السجل المالي. [amountRaw] تُبقي القيمة كما خزّنها SQLite
/// (قد تكون نصاً تالفاً في بيانات قديمة) بينما [amountOrNull] لا تخترع صفراً.
class LedgerEntryRow extends DbRow {
  const LedgerEntryRow(super.values);
  String get rowUid => text('row_uid');
  int get legacySeq => integer('legacy_seq');
  String get origin => text('origin');
  String get id => text('id');
  String get opId => text('op_id');
  String get kind => text('kind');
  String get rawType => text('raw_type');
  Object? get amountRaw => raw('amount');
  double? get amountOrNull => doubleOrNull('amount');
  String? get occurredAtRaw => textOrNull('occurred_at_raw');
  String? get occurredAtUtc => textOrNull('occurred_at_utc');
  String? get subscriberId => textOrNull('subscriber_id');
  String? get portalSubscriptionId => textOrNull('portal_subscription_id');
  String get source => text('source');
  String? get description => textOrNull('description');
  String? get fundingAccount => textOrNull('funding_account');
  String? get archiveCycleId => textOrNull('archive_cycle_id');
  String? get archiveSubject => textOrNull('archive_subject');
  int? get priorDebtPayment => intOrNull('prior_debt_payment');
  bool get removed => flag('removed');
  String? get rebateMonth => textOrNull('rebate_month');
  String? get category => textOrNull('category');
  String? get workKind => textOrNull('work_kind');
  String? get workMonth => textOrNull('work_month');
  String? get workRef => textOrNull('work_ref');
  String? get itemName => textOrNull('item_name');
  double? get salePrice => doubleOrNull('sale_price');
  double? get capitalPart => doubleOrNull('capital_part');
  String? get workExpenseCategory => textOrNull('work_expense_category');
  String? get workSubscriber => textOrNull('work_subscriber');
  String get rawJson => text('raw_json');
  String get createdAt => text('created_at');
}

class PaymentRow extends DbRow {
  const PaymentRow(super.values);
  String get transactionUid => text('transaction_uid');
  String? get paymentSubject => textOrNull('payment_subject');
  String? get fundingAccount => textOrNull('funding_account');
  String? get receivedFrom => textOrNull('received_from');
  String? get collectedBy => textOrNull('collected_by');
  double? get expectedDebt => doubleOrNull('expected_debt');
  String? get archiveCycleId => textOrNull('archive_cycle_id');
}

class ExpenseRow extends DbRow {
  const ExpenseRow(super.values);
  String get transactionUid => text('transaction_uid');
  String? get category => textOrNull('category');
  String? get vendor => textOrNull('vendor');
  String? get fundingAccount => textOrNull('funding_account');
}

class RebateRow extends DbRow {
  const RebateRow(super.values);
  String get transactionUid => text('transaction_uid');
  String get rebateMonth => text('rebate_month');
}

class DeletedOperationRow extends DbRow {
  const DeletedOperationRow(super.values);
  String get rowUid => text('row_uid');
  String? get deletedId => textOrNull('deleted_id');
  String? get opId => textOrNull('op_id');
  String? get source => textOrNull('source');
  String? get at => textOrNull('at');
  String get rawJson => text('raw_json');
}

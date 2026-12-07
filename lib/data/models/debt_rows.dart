import 'db_row.dart';

class DebtBasisRow extends DbRow {
  const DebtBasisRow(super.values);
  String get subscriptionId => text('subscription_id');
  double get baseAmount => number('base_amount');
  int get cutoffId => integer('cutoff_id');
}

class DebtMirrorRow extends DbRow {
  const DebtMirrorRow(super.values);
  String get subscriptionId => text('subscription_id');
  double get amount => number('amount');
}

class DebtMergePolicyRow extends DbRow {
  const DebtMergePolicyRow(super.values);
  String get subscriptionId => text('subscription_id');
  String get policy => text('policy');
}

class DebtOperationRow extends DbRow {
  const DebtOperationRow(super.values);
  String get opKey => text('op_key');
  String? get subscriberId => textOrNull('subscriber_id');
  double get added => number('added');
  String get rawJson => text('raw_json');
}

class DebtIntentRow extends DbRow {
  const DebtIntentRow(super.values);
  String get opId => text('op_id');
  String get subscriberId => text('subscriber_id');
  double get amount => number('amount');
  String? get chargeNote => textOrNull('charge_note');
  String? get payNote => textOrNull('pay_note');
  double? get portalCost => doubleOrNull('portal_cost');
  bool get paid => flag('paid');
  String get status => text('status');
  String? get reason => textOrNull('reason');
  String? get source => textOrNull('source');
  String? get endBefore => textOrNull('end_before');
  String? get confirmedAt => textOrNull('confirmed_at');
  String get createdAt => text('created_at');
  String get updatedAt => text('updated_at');
  String get rawJson => text('raw_json');
}

class DebtServiceExceptionRow extends DbRow {
  const DebtServiceExceptionRow(super.values);
  String get exceptionKey => text('exception_key');
  String get rawJson => text('raw_json');
}

import 'db_row.dart';

class ClosedPeriodRow extends DbRow {
  const ClosedPeriodRow(super.values);
  String get id => text('id');
  String? get opId => textOrNull('op_id');
  String get kind => text('kind');
  String? get month => textOrNull('month');
  String? get cycleFrom => textOrNull('cycle_from');
  String? get cycleTo => textOrNull('cycle_to');
  String get closedAt => text('closed_at');
  double? get collected => doubleOrNull('collected');
  double? get expenses => doubleOrNull('expenses');
  double? get portalFunding => doubleOrNull('portal_funding');
  double? get activationCosts => doubleOrNull('activation_costs');
  int? get activations => intOrNull('activations');
  double? get activationsAmount => doubleOrNull('activations_amount');
  double? get priorDebtCollected => doubleOrNull('prior_debt_collected');
  double? get currentDebtCollected => doubleOrNull('current_debt_collected');
  double? get rebateReceived => doubleOrNull('rebate_received');
  double? get archivedDebtCollected => doubleOrNull('archived_debt_collected');
  double? get netCashFlow => doubleOrNull('net_cash_flow');
  double? get previousDebtCollected => doubleOrNull('previous_debt_collected');
  double? get subscriptionNetFlow => doubleOrNull('subscription_net_flow');
  double? get ownerDue => doubleOrNull('owner_due');
  double? get ownerPaid => doubleOrNull('owner_paid');
  double? get debtTotal => doubleOrNull('debt_total');
  String? get note => textOrNull('note');
  bool get legacy => flag('legacy');
  String get rawJson => text('raw_json');
}

class ClosedPeriodDebtorRow extends DbRow {
  const ClosedPeriodDebtorRow(super.values);
  String get periodId => text('period_id');
  String get subscriberId => text('subscriber_id');
  double get debt => number('debt');
  String? get rawJson => textOrNull('raw_json');
}

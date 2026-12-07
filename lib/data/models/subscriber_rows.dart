import 'db_row.dart';

class SubscriberRow extends DbRow {
  const SubscriberRow(super.values);
  String get id => text('id');
  String? get portalSubscriptionId => textOrNull('portal_subscription_id');
  String? get username => textOrNull('username');
  String? get name => textOrNull('name');
  String? get phone => textOrNull('phone');
  double get openingDebt => number('opening_debt');
  double get ledgerAdjust => number('ledger_adjust');
  int get ledgerVersion => integer('ledger_version');
  double get legacyDebt => number('legacy_debt');
  bool get suspended => flag('suspended');
  int get legacySeq => integer('legacy_seq');
  String get rawJson => text('raw_json');
}

class PortalSubscriptionRow extends DbRow {
  const PortalSubscriptionRow(super.values);
  String get subscriptionId => text('subscription_id');
  String? get customerId => textOrNull('customer_id');
  String? get username => textOrNull('username');
  String? get status => textOrNull('status');
  String? get expiresAt => textOrNull('expires_at');
  bool? get hasActiveSession {
    final value = intOrNull('has_active_session');
    return value == null ? null : value != 0;
  }

  String? get planName => textOrNull('plan_name');
  String get rawJson => text('raw_json');
  String get syncedAt => text('synced_at');
}

class SuspendedSubscriptionRow extends DbRow {
  const SuspendedSubscriptionRow(super.values);
  String get subscriptionId => text('subscription_id');
  String get suspendedAt => text('suspended_at');
  String? get source => textOrNull('source');
}

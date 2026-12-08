import 'db_row.dart';

class WaServerRow extends DbRow {
  const WaServerRow(super.values);
  String get id => text('id');
  String? get name => textOrNull('name');
  String? get url => textOrNull('url');
  String? get altUrl => textOrNull('alt_url');
  String? get role => textOrNull('role');
  String? get lastGood => textOrNull('last_good');
}

class WaRuleRow extends DbRow {
  const WaRuleRow(super.values);
  String get eventType => text('event_type');
  String get configJson => text('config_json');
  String get updatedAt => text('updated_at');
}

class WaTemplateRow extends DbRow {
  const WaTemplateRow(super.values);
  String get eventType => text('event_type');
  String get variantId => text('variant_id');
  String? get name => textOrNull('name');
  String get templateText => text('text');
}

class WaActiveTemplateRow extends DbRow {
  const WaActiveTemplateRow(super.values);
  String get eventType => text('event_type');
  String get variantId => text('variant_id');
}

class WaConsentRow extends DbRow {
  const WaConsentRow(super.values);
  String get subscriberId => text('subscriber_id');
  String get status => text('status');
  String? get at => textOrNull('at');
  String? get source => textOrNull('source');

  /// null = كل الأنواع.
  String? get typesJson => textOrNull('types_json');
}

class WaConsentHistoryRow extends DbRow {
  const WaConsentHistoryRow(super.values);
  int? get id => intOrNull('id');
  String? get subscriberId => textOrNull('subscriber_id');
  String? get status => textOrNull('status');
  String? get at => textOrNull('at');
  String? get rawJson => textOrNull('raw_json');
}

class WaStoppedRow extends DbRow {
  const WaStoppedRow(super.values);
  String get subscriberId => text('subscriber_id');
  String? get at => textOrNull('at');
  String? get reason => textOrNull('reason');
}

class WaHandledEventRow extends DbRow {
  const WaHandledEventRow(super.values);
  String get eventId => text('event_id');
  String get handledAt => text('handled_at');
}

class WaCommLogRow extends DbRow {
  const WaCommLogRow(super.values);
  int? get id => intOrNull('id');
  String? get subscriberId => textOrNull('subscriber_id');
  String? get eventType => textOrNull('event_type');
  String? get status => textOrNull('status');
  String get at => text('at');
  String? get bodyHash => textOrNull('body_hash');
  String? get rawJson => textOrNull('raw_json');
}

class WaOutboxRow extends DbRow {
  const WaOutboxRow(super.values);
  String get opId => text('op_id');
  String get kind => text('kind');
  String get payloadJson => text('payload_json');
  String? get status => textOrNull('status');
  bool get rejected => flag('rejected');
  String? get error => textOrNull('error');
  String get createdAt => text('created_at');
  String? get subscriberId => textOrNull('subscriber_id');
  String? get eventType => textOrNull('event_type');
  String? get scheduledAt => textOrNull('scheduled_at');
  String? get expiresAt => textOrNull('expires_at');
  String? get updatedAt => textOrNull('updated_at');
  int get attempts => integer('attempts');
}

class WaRevisionRow extends DbRow {
  const WaRevisionRow(super.values);
  String get subscriberId => text('subscriber_id');
  int get rev => integer('rev');
  String? get fp => textOrNull('fp');
  String? get at => textOrNull('at');
  String? get expires => textOrNull('expires');
  double? get debt => doubleOrNull('debt');
}

class WaOpReviewRow extends DbRow {
  const WaOpReviewRow(super.values);
  int? get id => intOrNull('id');
  String get rawJson => text('raw_json');
  String? get status => textOrNull('status');
}

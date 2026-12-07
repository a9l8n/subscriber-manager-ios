import 'db_row.dart';

class OntReadingRow extends DbRow {
  const OntReadingRow(super.values);
  int? get id => intOrNull('id');
  String? get subscriberId => textOrNull('subscriber_id');
  String get username => text('username');
  String? get deviceKey => textOrNull('device_key');
  String? get status => textOrNull('status');
  double? get rxPower => doubleOrNull('rx_power');
  String get readAt => text('read_at');
  String get source => text('source');
}

class OntLatestRow extends DbRow {
  const OntLatestRow(super.values);
  String get subscriberId => text('subscriber_id');
  String? get username => textOrNull('username');
  String? get deviceKey => textOrNull('device_key');
  String? get status => textOrNull('status');
  double? get rxPower => doubleOrNull('rx_power');
  String? get readAt => textOrNull('read_at');
}

class OntArchivedDeviceRow extends DbRow {
  const OntArchivedDeviceRow(super.values);
  int? get id => intOrNull('id');
  String? get subscriberId => textOrNull('subscriber_id');
  String? get deviceKey => textOrNull('device_key');
  String get historyJson => text('history_json');
  String get endedAt => text('ended_at');
}

class OntTriedRow extends DbRow {
  const OntTriedRow(super.values);
  String get username => text('username');
  String get triedAt => text('tried_at');
}

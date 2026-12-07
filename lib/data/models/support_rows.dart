import 'db_row.dart';

class SettingRow extends DbRow {
  const SettingRow(super.values);
  String get key => text('key');
  String get valueJson => text('value_json');
  String get updatedAt => text('updated_at');
}

class CacheRow extends DbRow {
  const CacheRow(super.values);
  String get key => text('key');
  String get valueJson => text('value_json');
  String get updatedAt => text('updated_at');
}

class AppDocumentRow extends DbRow {
  const AppDocumentRow(super.values);
  String get key => text('key');
  String get valueJson => text('value_json');
  String get updatedAt => text('updated_at');
}

class DbMetaRow extends DbRow {
  const DbMetaRow(super.values);
  String get key => text('key');
  String get value => text('value');
}

class NotificationLogRow extends DbRow {
  const NotificationLogRow(super.values);
  String get id => text('id');
  String? get kind => textOrNull('kind');
  String? get ref => textOrNull('ref');
  String? get title => textOrNull('title');
  String? get body => textOrNull('body');
  String? get eventKey => textOrNull('event_key');
  String? get type => textOrNull('type');
  String get at => text('at');
  String? get rawJson => textOrNull('raw_json');
}

class NotificationSeenRow extends DbRow {
  const NotificationSeenRow(super.values);
  String get id => text('id');
  String get at => text('at');
}

class AuditCorrectionRow extends DbRow {
  const AuditCorrectionRow(super.values);
  String get id => text('id');
  String? get appliedAt => textOrNull('applied_at');
  String get rawJson => text('raw_json');
}

class ReconciliationRow extends DbRow {
  const ReconciliationRow(super.values);
  int? get id => intOrNull('id');
  String? get kind => textOrNull('kind');
  String? get subscriberId => textOrNull('subscriber_id');
  String? get name => textOrNull('name');
  double? get beforeAmount => doubleOrNull('before_amount');
  double? get afterAmount => doubleOrNull('after_amount');
  String? get reason => textOrNull('reason');
  String? get at => textOrNull('at');
  String? get rawJson => textOrNull('raw_json');
}

class MergeConflictRow extends DbRow {
  const MergeConflictRow(super.values);
  int? get id => intOrNull('id');
  String? get kind => textOrNull('kind');
  String? get conflictKey => textOrNull('conflict_key');
  String? get keptJson => textOrNull('kept_json');
  String? get otherJson => textOrNull('other_json');
  String? get at => textOrNull('at');
}

class FinanceResetRow extends DbRow {
  const FinanceResetRow(super.values);
  String get id => text('id');
  String get rawJson => text('raw_json');
}

class ImportRunRow extends DbRow {
  const ImportRunRow(super.values);
  int? get id => intOrNull('id');
  String get sourceFingerprint => text('source_fingerprint');
  String? get sourceVersion => textOrNull('source_version');
  String get startedAt => text('started_at');
  String? get completedAt => textOrNull('completed_at');
  String get status => text('status');
  String? get reportJson => textOrNull('report_json');
}

class QuarantineRow extends DbRow {
  const QuarantineRow(super.values);
  int? get id => intOrNull('id');
  String get importFingerprint => text('import_fingerprint');
  String get entity => text('entity');
  int? get legacyIndex => intOrNull('legacy_index');
  String get reason => text('reason');
  String get rawJson => text('raw_json');
}

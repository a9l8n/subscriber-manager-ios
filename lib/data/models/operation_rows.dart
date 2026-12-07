import 'db_row.dart';

class OperationRow extends DbRow {
  const OperationRow(super.values);
  String get opId => text('op_id');
  String get kind => text('kind');
  String get status => text('status');
  String get source => text('source');
  String? get subjectId => textOrNull('subject_id');
  double? get amount => doubleOrNull('amount');
  String get payloadHash => text('payload_hash');
  String? get resultJson => textOrNull('result_json');
  String? get error => textOrNull('error');
  String get createdAt => text('created_at');
  String? get committedAt => textOrNull('committed_at');
}

class OperationConflictRow extends DbRow {
  const OperationConflictRow(super.values);
  int? get id => intOrNull('id');
  String get opId => text('op_id');
  String get kind => text('kind');
  String get localJson => text('local_json');
  String? get remoteJson => textOrNull('remote_json');
  String get reason => text('reason');
  String get status => text('status');
  String get createdAt => text('created_at');
  String? get resolvedAt => textOrNull('resolved_at');
}

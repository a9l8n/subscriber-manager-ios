import 'db_row.dart';

class OwnerEntryRow extends DbRow {
  const OwnerEntryRow(super.values);
  String get id => text('id');
  String get kind => text('kind');
  double get amount => number('amount');
  String? get entryDate => textOrNull('entry_date');
  String? get note => textOrNull('note');

  /// قد تكون bool أو رقماً أو نصاً حسب ما خزّنه التطبيق القديم.
  Object? get voided => jsonScalar('voided');
  Object? get toCard => jsonScalar('to_card');
  Object? get cashAffected => jsonScalar('cash_affected');
  String get rawJson => text('raw_json');
}

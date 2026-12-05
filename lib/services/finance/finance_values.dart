/// SQLite/JSON legacy flags were sometimes written as numeric 0 or 1.
bool? readFinanceFlag(Object? value) => switch (value) {
  bool flag => flag,
  num number when number == 0 => false,
  num number when number == 1 => true,
  _ => null,
};

/// Unknown, fractional, and non-finite values cannot be used as measurements.
int? readWholeDinars(Object? raw, {bool signed = false}) {
  final value = raw is num
      ? raw
      : raw is String
      ? num.tryParse(raw)
      : null;
  if (value == null ||
      !value.isFinite ||
      value.abs() > 999999999999999 ||
      value != value.truncate() ||
      (!signed && value < 0)) {
    return null;
  }
  return value.toInt();
}

Map<String, dynamic> normalizeFinanceFlags(
  Map<String, dynamic> row,
  Iterable<String> fields,
) {
  Map<String, dynamic>? normalized;
  for (final field in fields) {
    final value = row[field];
    if (value is! num) continue;
    if (readFinanceFlag(value) case final bool flag) {
      (normalized ??= {...row})[field] = flag;
    }
  }
  return normalized ?? row;
}

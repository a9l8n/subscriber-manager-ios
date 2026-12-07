import 'dart:convert';

/// صف SQLite خام مع وصولات مُنمّطة.
///
/// لا يُحوَّل أي حقل ناقص أو غير صالح إلى صفر بصمت:
/// - [number] للقيم المؤكدة فقط.
/// - [doubleOrNull] تُرجع null للقيمة غير الصالحة،
///   و[raw] تُرجع القيمة كما خزّنها SQLite للحفاظ على السلوك القديم عند الحاجة.
class DbRow {
  const DbRow(this.values);

  final Map<String, Object?> values;

  String text(String column) => '${values[column] ?? ''}';

  String? textOrNull(String column) {
    final value = values[column];
    return value == null ? null : '$value';
  }

  // لا cast قسري: قيمة نصية تالفة في بيانات قديمة ترجع null ولا تُحوَّل لصفر.
  int? intOrNull(String column) {
    final value = values[column];
    return value is num ? value.toInt() : null;
  }

  int integer(String column, {int fallback = 0}) =>
      intOrNull(column) ?? fallback;

  double? doubleOrNull(String column) {
    final value = values[column];
    return value is num ? value.toDouble() : null;
  }

  double number(String column, {double fallback = 0}) =>
      doubleOrNull(column) ?? fallback;

  bool flag(String column) => (intOrNull(column) ?? 0) != 0;

  Object? raw(String column) => values[column];

  bool contains(String column) => values.containsKey(column);

  /// قيمة مخزّنة كنص JSON (مثل voided/toCard التي قد تكون bool أو رقماً).
  Object? jsonScalar(String column) {
    final value = values[column];
    if (value == null) return null;
    try {
      return jsonDecode('$value');
    } catch (_) {
      return value;
    }
  }

  Map<String, Object?> get unmodifiable =>
      Map<String, Object?>.unmodifiable(values);
}

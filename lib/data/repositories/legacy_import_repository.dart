import 'dart:convert';

import '../access/read_session.dart';
import '../models/support_rows.dart';

/// قراءة بيانات دعم الاستيراد: الحقول غير المعروفة، سجل الاستيراد، والحجر.
class LegacyImportRepository {
  const LegacyImportRepository();

  /// مفتاح كل صف: `entity|rowKey` → {field: value}.
  Future<Map<String, Map<String, Object?>>> unknownFields(ReadSession s) async {
    final out = <String, Map<String, Object?>>{};
    for (final row in await s.query('legacy_unknown_fields',
        orderBy: 'entity ASC, row_key ASC, field ASC')) {
      final key = '${row['entity']}|${row['row_key']}';
      (out[key] ??= {})['${row['field']}'] = jsonDecode('${row['value_json']}');
    }
    return out;
  }

  Future<List<ImportRunRow>> runs(ReadSession s) async =>
      (await s.query('import_runs', orderBy: 'id ASC'))
          .map(ImportRunRow.new)
          .toList();

  Future<ImportRunRow?> runByFingerprint(
      ReadSession s, String fingerprint) async {
    final row = await s.first('import_runs',
        where: 'source_fingerprint = ?', whereArgs: [fingerprint]);
    return row == null ? null : ImportRunRow(row);
  }

  Future<List<QuarantineRow>> quarantine(ReadSession s,
          {String? fingerprint}) async =>
      (await s.query('import_quarantine',
              where: fingerprint == null ? null : 'import_fingerprint = ?',
              whereArgs: fingerprint == null ? null : [fingerprint],
              orderBy: 'id ASC'))
          .map(QuarantineRow.new)
          .toList();
}

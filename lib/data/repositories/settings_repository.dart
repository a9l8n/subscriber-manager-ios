import 'dart:convert';

import '../access/read_session.dart';
import '../models/support_rows.dart';

/// إعدادات التطبيق والقيم المفردة والكاش.
class SettingsRepository {
  const SettingsRepository();

  Future<List<SettingRow>> all(ReadSession s) async =>
      (await s.query('settings', orderBy: 'key ASC')).map(SettingRow.new).toList();

  Future<SettingRow?> byKey(ReadSession s, String key) async {
    final row = await s.first('settings', where: 'key = ?', whereArgs: [key]);
    return row == null ? null : SettingRow(row);
  }

  /// كل الإعدادات مفكوكة JSON. القيمة المخزّنة 'null' تصبح null.
  Future<Map<String, Object?>> asMap(ReadSession s) async => {
        for (final row in await all(s)) row.key: jsonDecode(row.valueJson),
      };

  Future<Object?> value(ReadSession s, String key) async {
    final row = await byKey(s, key);
    return row == null ? null : jsonDecode(row.valueJson);
  }

  Future<List<CacheRow>> cache(ReadSession s) async =>
      (await s.query('cache_entries', orderBy: 'key ASC'))
          .map(CacheRow.new)
          .toList();

  Future<Object?> cacheValue(ReadSession s, String key) async {
    final row = await s.first('cache_entries', where: 'key = ?', whereArgs: [key]);
    return row == null ? null : jsonDecode('${row['value_json']}');
  }

  Future<AppDocumentRow?> appDocument(ReadSession s, String key) async {
    final row = await s.first('app_documents', where: 'key = ?', whereArgs: [key]);
    return row == null ? null : AppDocumentRow(row);
  }

  Future<Object?> appDocumentValue(ReadSession s, String key) async =>
      jsonDecode((await appDocument(s, key))?.valueJson ?? 'null');

  Future<DbMetaRow?> meta(ReadSession s, String key) async {
    final row = await s.first('db_meta', where: 'key = ?', whereArgs: [key]);
    return row == null ? null : DbMetaRow(row);
  }
}

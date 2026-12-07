import 'dart:convert';

import '../access/read_session.dart';
import '../models/owner_rows.dart';

/// دفتر المالك والقيم المفردة المرتبطة به (افتتاحي/مطابقات/دورة/تصفير).
class OwnerRepository {
  const OwnerRepository();

  Future<List<OwnerEntryRow>> entries(ReadSession s) async =>
      (await s.query('owner_entries', orderBy: 'rowid ASC'))
          .map(OwnerEntryRow.new)
          .toList();

  Future<Map<String, Object?>> documents(ReadSession s) async => {
        for (final row in await s.query('owner_documents', orderBy: 'key ASC'))
          '${row['key']}': jsonDecode('${row['value_json']}'),
      };

  Future<Object?> document(ReadSession s, String key) async {
    final row = await s.first('owner_documents', where: 'key = ?', whereArgs: [key]);
    return row == null ? null : jsonDecode('${row['value_json']}');
  }
}

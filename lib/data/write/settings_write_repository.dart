import 'dart:convert';

import '../db/unit_of_work.dart';
import 'write_errors.dart';

/// كتابة الإعدادات بقفل إصدار. المفتاح الواحد له مالك واحد وقيمة واحدة.
class SettingsWriteRepository {
  SettingsWriteRepository(this.txn);

  final UnitOfWorkTxn txn;

  /// [expectedRevision] اختياري: عند تمريره يجب أن يطابق الإصدار الحالي
  /// (0 = لم يُكتب بعد). يرجع الإصدار الجديد.
  Future<int> put(String key, Object? value, {int? expectedRevision}) async {
    final rows = await txn.query('settings',
        where: 'key = ?', whereArgs: [key], limit: 1);
    final current = rows.isEmpty
        ? 0
        : ((rows.first['revision'] as num?) ?? 0).toInt();
    if (expectedRevision != null && expectedRevision != current) {
      throw StaleWriteException(
        table: 'settings',
        key: key,
        expectedRevision: expectedRevision,
        actualRevision: current,
      );
    }
    final next = current + 1;
    final stamp = DateTime.now().toUtc().toIso8601String();
    if (rows.isEmpty) {
      await txn.insert('settings', {
        'key': key,
        'value_json': jsonEncode(value),
        'updated_at': stamp,
        'revision': next,
      });
    } else {
      final changed = await txn.update(
        'settings',
        {
          'value_json': jsonEncode(value),
          'updated_at': stamp,
          'revision': next,
        },
        where: 'key = ? AND revision = ?',
        whereArgs: [key, current],
      );
      if (changed != 1) {
        throw StaleWriteException(
          table: 'settings',
          key: key,
          expectedRevision: current,
          actualRevision: -1,
        );
      }
    }
    return next;
  }

  Future<Object?> read(String key) async {
    final rows = await txn.query('settings',
        where: 'key = ?', whereArgs: [key], limit: 1);
    return rows.isEmpty ? null : jsonDecode('${rows.first['value_json']}');
  }
}

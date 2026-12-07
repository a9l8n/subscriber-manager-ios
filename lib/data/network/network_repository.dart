import 'dart:convert';

import 'package:sqflite/sqflite.dart';

import '../db/unit_of_work.dart';
import '../write/write_errors.dart';

/// علاقة المشترك بشبكة FAT/FDT مع قفل إصدار يمنع الكتابة من لقطة قديمة.
class NetworkRepository {
  const NetworkRepository();

  Future<void> putFat(Database db,
          {required String fatId, String? zone, String? label}) =>
      UnitOfWork(db).run((txn) async {
        await txn.insert(
          'network_fats',
          {
            'fat_id': fatId,
            'zone': zone,
            'label': label,
            'raw_json': jsonEncode({'fatId': fatId, 'zone': zone}),
            'updated_at': DateTime.now().toUtc().toIso8601String(),
          },
          conflictAlgorithm: ConflictAlgorithm.replace,
        );
      });

  /// [expectedRevision] = null يعني كتابة عمياء مسموحة؛ تمريره يفرض المطابقة.
  Future<int> assign(
    Database db,
    String subscriberId, {
    required String fatId,
    String? fdtId,
    String? zone,
    int? expectedRevision,
  }) async {
    var next = 0;
    await UnitOfWork(db).run((txn) async {
      final rows = await txn.query('subscriber_network',
          where: 'subscriber_id = ?', whereArgs: [subscriberId], limit: 1);
      final current = rows.isEmpty
          ? 0
          : (((rows.first['revision'] as num?) ?? 0).toInt());
      if (expectedRevision != null && expectedRevision != current) {
        throw StaleWriteException(
          table: 'subscriber_network',
          key: subscriberId,
          expectedRevision: expectedRevision,
          actualRevision: current,
        );
      }
      next = current + 1;
      final stamp = DateTime.now().toUtc().toIso8601String();
      if (rows.isEmpty) {
        await txn.insert('subscriber_network', {
          'subscriber_id': subscriberId,
          'fat_id': fatId,
          'fdt_id': fdtId,
          'zone': zone,
          'revision': next,
          'updated_at': stamp,
        });
      } else {
        final changed = await txn.update(
          'subscriber_network',
          {
            'fat_id': fatId,
            'fdt_id': fdtId,
            'zone': zone,
            'revision': next,
            'updated_at': stamp,
          },
          where: 'subscriber_id = ? AND revision = ?',
          whereArgs: [subscriberId, current],
        );
        if (changed != 1) {
          throw StaleWriteException(
            table: 'subscriber_network',
            key: subscriberId,
            expectedRevision: current,
            actualRevision: -1,
          );
        }
      }
    });
    return next;
  }

  Future<Map<String, Object?>?> of(Database db, String subscriberId) async {
    final rows = await db.query('subscriber_network',
        where: 'subscriber_id = ?', whereArgs: [subscriberId], limit: 1);
    return rows.isEmpty ? null : rows.first;
  }

  Future<List<Map<String, Object?>>> subscribersOfFat(
          Database db, String fatId) =>
      db.query('subscriber_network',
          where: 'fat_id = ?', whereArgs: [fatId], orderBy: 'subscriber_id ASC');
}

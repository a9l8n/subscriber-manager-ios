import '../db/unit_of_work.dart';
import 'write_errors.dart';

/// كتابة دفتر المالك: إضافة حركة أو إلغاؤها (لا حذف)، بقفل إصدار.
class OwnerWriteRepository {
  OwnerWriteRepository(this.txn);

  final UnitOfWorkTxn txn;

  Future<void> insertEntry({
    required String id,
    required String kind,
    required double amount,
    String? date,
    String? note,
    Object? voided,
    Object? toCard,
    Object? cashAffected,
  }) async {
    await txn.insert('owner_entries', {
      'id': id,
      'kind': kind,
      'amount': amount,
      'entry_date': date,
      'note': note,
      'voided': voided == null ? null : _jsonScalar(voided),
      'to_card': toCard == null ? null : _jsonScalar(toCard),
      'cash_affected':
          cashAffected == null ? null : _jsonScalar(cashAffected),
      'raw_json': '{}',
      'revision': 0,
    });
  }

  /// إلغاء حركة (void) بالمعنى المالي، مع منع الكتابة من لقطة قديمة.
  Future<void> voidEntry(String id, int expectedRevision,
      {required String reason}) async {
    final changed = await txn.update(
      'owner_entries',
      {
        'voided': _jsonScalar(true),
        'note': reason,
        'revision': expectedRevision + 1,
      },
      where: 'id = ? AND revision = ?',
      whereArgs: [id, expectedRevision],
    );
    if (changed != 1) {
      final rows = await txn.query('owner_entries',
          where: 'id = ?', whereArgs: [id], limit: 1);
      throw StaleWriteException(
        table: 'owner_entries',
        key: id,
        expectedRevision: expectedRevision,
        actualRevision: rows.isEmpty
            ? -1
            : ((rows.first['revision'] as num?) ?? 0).toInt(),
      );
    }
  }

  static String _jsonScalar(Object value) {
    if (value is num || value is bool) return '$value';
    return '"$value"';
  }
}

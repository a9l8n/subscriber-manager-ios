import '../db/unit_of_work.dart';
import 'write_errors.dart';

/// كتابة المشتركين المحليين مع قفل إصدار (revision) يمنع الكتابة من لقطة قديمة.
class SubscriberWriteRepository {
  SubscriberWriteRepository(this.txn);

  final UnitOfWorkTxn txn;

  Future<void> insert({
    required String id,
    String? portalSubscriptionId,
    String? username,
    String? name,
    String? phone,
    double openingDebt = 0,
    double ledgerAdjust = 0,
    int ledgerVersion = 0,
    double legacyDebt = 0,
  }) async {
    final stamp = DateTime.now().toUtc().toIso8601String();
    await txn.insert('subscribers', {
      'id': id,
      'portal_subscription_id': portalSubscriptionId,
      'username': username,
      'name': name,
      'phone': phone,
      'opening_debt': openingDebt,
      'ledger_adjust': ledgerAdjust,
      'ledger_version': ledgerVersion,
      'legacy_debt': legacyDebt,
      'legacy_seq': 0,
      'raw_json': '{}',
      'created_at': stamp,
      'updated_at': stamp,
      'revision': 0,
    });
  }

  /// تحديث مقارن: يفشل إن تغيّر الصف منذ قراءة [expectedRevision].
  /// لا يسمح بتعديل raw_json إطلاقاً.
  Future<int> updateWithRevision(
    String id,
    int expectedRevision,
    Map<String, Object?> changes,
  ) async {
    if (changes.containsKey('raw_json')) {
      throw ArgumentError('raw_json غير قابل للتعديل');
    }
    final next = expectedRevision + 1;
    final changed = await txn.update(
      'subscribers',
      {
        ...changes,
        'revision': next,
        'updated_at': DateTime.now().toUtc().toIso8601String(),
      },
      where: 'id = ? AND revision = ?',
      whereArgs: [id, expectedRevision],
    );
    if (changed != 1) {
      final rows = await txn.query('subscribers',
          where: 'id = ?', whereArgs: [id], limit: 1);
      throw StaleWriteException(
        table: 'subscribers',
        key: id,
        expectedRevision: expectedRevision,
        actualRevision:
            rows.isEmpty ? -1 : ((rows.first['revision'] as num?) ?? 0).toInt(),
      );
    }
    return next;
  }

  Future<int?> revisionOf(String id) async {
    final rows = await txn.query('subscribers',
        where: 'id = ?', whereArgs: [id], limit: 1);
    return rows.isEmpty ? null : ((rows.first['revision'] as num?) ?? 0).toInt();
  }
}

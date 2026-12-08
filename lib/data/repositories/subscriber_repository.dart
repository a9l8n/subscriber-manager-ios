import '../access/read_session.dart';
import '../models/subscriber_rows.dart';

/// قراءة المشتركين المحليين واشتراكات البوابة.
///
/// الترتيب حتمي: `legacy_seq` يحفظ ترتيب القائمة الأصلية، ثم `id` كفاصل.
class SubscriberRepository {
  const SubscriberRepository();

  Future<List<SubscriberRow>> all(ReadSession s) async =>
      (await s.query('subscribers', orderBy: 'legacy_seq ASC, id ASC'))
          .map(SubscriberRow.new)
          .toList();

  Future<SubscriberRow?> byId(ReadSession s, String id) async {
    final row = await s.first('subscribers', where: 'id = ?', whereArgs: [id]);
    return row == null ? null : SubscriberRow(row);
  }

  /// بحث نصي موحّد في حقول العرض والهوية (الاسم، المستخدم، الهاتف، رقم البوابة، المعرف).
  ///
  /// - `LIKE` مع `ESCAPE` صريح: `%` و`_` في استعلام المستخدم حرفية لا أوعية.
  /// - الترتيب حتمي كما في [all]: `legacy_seq` ثم `id`.
  (String?, List<Object?>) _searchArgs(String? query) {
    final q = query?.trim() ?? '';
    if (q.isEmpty) return (null, const []);
    final like = q
        .replaceAll(r'\', r'\\')
        .replaceAll('%', r'\%')
        .replaceAll('_', r'\_');
    final pattern = '%$like%';
    const columns = [
      'name',
      'username',
      'phone',
      'portal_subscription_id',
      'id'
    ];
    final clause =
        '(${columns.map((c) => "COALESCE($c,'') LIKE ? ESCAPE '\\'").join(' OR ')})';
    return (clause, List<Object?>.filled(columns.length, pattern));
  }

  Future<int> countMatching(ReadSession s, {String? query}) {
    final (where, args) = _searchArgs(query);
    return s.count('subscribers', where: where, whereArgs: args);
  }

  Future<List<SubscriberRow>> searchPage(
    ReadSession s, {
    String? query,
    required int limit,
    required int offset,
  }) async {
    final (where, args) = _searchArgs(query);
    return (await s.query(
      'subscribers',
      where: where,
      whereArgs: args,
      orderBy: 'legacy_seq ASC, id ASC',
      limit: limit,
      offset: offset,
    ))
        .map(SubscriberRow.new)
        .toList();
  }

  /// قد يكون أكثر من صف: التكرار التاريخي لا يُرفض ولا يُدمج.
  Future<List<SubscriberRow>> byPortalId(ReadSession s, String portalId) async =>
      (await s.query('subscribers',
              where: 'portal_subscription_id = ?',
              whereArgs: [portalId],
              orderBy: 'legacy_seq ASC, id ASC'))
          .map(SubscriberRow.new)
          .toList();

  Future<List<PortalSubscriptionRow>> portalSubscriptions(ReadSession s) async =>
      (await s.query('portal_subscriptions', orderBy: 'subscription_id ASC'))
          .map(PortalSubscriptionRow.new)
          .toList();

  Future<PortalSubscriptionRow?> portalSubscription(
      ReadSession s, String subscriptionId) async {
    final row = await s.first('portal_subscriptions',
        where: 'subscription_id = ?', whereArgs: [subscriptionId]);
    return row == null ? null : PortalSubscriptionRow(row);
  }

  Future<List<SuspendedSubscriptionRow>> suspended(ReadSession s) async =>
      (await s.query('suspended_subscriptions',
              orderBy: 'subscription_id ASC'))
          .map(SuspendedSubscriptionRow.new)
          .toList();

  /// اشتراكات بوابة مكررة لدى أكثر من عميل محلي (تُعرض للمراجعة لا تُحذف).
  Future<List<Map<String, Object?>>> duplicatePortalIds(ReadSession s) =>
      s.rawQuery('SELECT * FROM dq_duplicate_portal_ids');
}

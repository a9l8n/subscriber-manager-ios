import 'central_api_client.dart';
import 'central_reachability.dart';
import 'central_repositories.dart';
import '../finance/finance_time.dart';

/// لقطة حالة من السيرفر بالشكل الذي تقرؤه شاشات التطبيق.
class CentralSnapshot {
  const CentralSnapshot({
    required this.revision,
    required this.state,
    required this.subscriptions,
    this.syncedAt,
    this.fromCache = false,
    this.fetchedAt,
  });

  final String revision;
  final Map<String, dynamic> state;
  final List<Map<String, dynamic>> subscriptions;
  final DateTime? syncedAt;

  /// من المخبأ المشفّر لا من السيرفر: قديمة، للعرض فقط.
  final bool fromCache;

  /// وقت جلب هذه اللقطة من السيرفر.
  final DateTime? fetchedAt;
}

/// تعذّر الوصول للسيرفر أثناء تحديث دوري: العرض الحالي يبقى لكنه غير محدّث.
class CentralOfflineRead implements Exception {
  const CentralOfflineRead();
}

/// خطأ بنص عربي مناسب للعرض مباشرة في الواجهات الحالية (تلتقط `StateError`).
StateError _userFacing(Object error) {
  if (error is CentralServerOffline) {
    return StateError(
        'السيرفر المركزي غير متاح. لا تُنفَّذ العمليات المالية بدونه؛ أعد المحاولة عند عودته.');
  }
  if (error is CentralApiOutcomeUnknown) {
    return StateError(
        'لم يصل رد السيرفر بعد إرسال العملية. تحقق من السجل قبل الإعادة؛ إعادتها بالمعرّف نفسه آمنة.');
  }
  if (error is CentralApiUnreachable) {
    return StateError('تعذّر الوصول إلى السيرفر المركزي.');
  }
  if (error is CentralApiIdentityException) {
    return StateError('تعذّر التحقق من هوية السيرفر المركزي.');
  }
  if (error is CentralApiException) {
    return StateError(error.status == 401
        ? 'انتهت الجلسة. أعد الدخول أو الاقتران.'
        : error.message);
  }
  return StateError('$error');
}

/// الجسر بين `AppState` والسيرفر المركزي: كل عملية مالية = طلب واحد بمفتاح
/// تكرار هو معرّف العملية نفسه، ولا يُكتب شيء محلياً. الحالة بعدها تأتي
/// بلقطة جديدة من السيرفر.
class CentralAppOps {
  CentralAppOps(this.repos);

  final CentralRepositories repos;

  CentralReachability get _reach => repos.reachability;

  /// يفشل مغلقاً قبل أي كتابة والأخطاء بنص عربي.
  Future<T> write<T>(Future<T> Function() run) async {
    try {
      await _reach.requireOnline();
      return await run();
    } catch (error) {
      if (error is StateError || error is ArgumentError) rethrow;
      throw _userFacing(error);
    }
  }

  Future<CentralSnapshot?> snapshot({String? known}) async {
    try {
      Map<String, dynamic> data;
      var fromCache = false;
      DateTime? fetchedAt;
      final cache = repos.cache;
      if (known == null && cache != null) {
        final read = await cache.get(repos.client, '/api/v1/state/snapshot');
        data = read.data;
        fromCache = read.fromCache;
        fetchedAt = read.fetchedAt;
      } else {
        try {
          data = await repos.client
              .get('/api/v1/state/snapshot', query: known == null ? null : {'known': known});
        } on CentralApiUnreachable {
          throw const CentralOfflineRead();
        }
        fetchedAt = DateTime.now().toUtc();
      }
      if (data['unchanged'] == true) return null;
      return CentralSnapshot(
        fromCache: fromCache,
        fetchedAt: fetchedAt,
        revision: '${data['revision']}',
        state: Map<String, dynamic>.from(data['state'] as Map),
        subscriptions: [
          for (final item in (data['subscriptions'] as List? ?? const []))
            if (item is Map) Map<String, dynamic>.from(item)
        ],
        syncedAt: DateTime.tryParse('${data['portalSyncedAt'] ?? ''}'),
      );
    } on CentralOfflineRead {
      rethrow;
    } catch (error) {
      throw _userFacing(error);
    }
  }

  static String? _stamp(DateTime? wall) =>
      wall == null ? null : wall.subtract(BaghdadTime.offset).toUtc().toIso8601String();

  Future<void> payment(String id, double amount,
          {required String opId,
          String note = '',
          double? expectedDebt,
          String? fundingAccount,
          bool priorDebt = false,
          String? archiveCycleId}) =>
      write(() => repos.finance.payment({
            'subscriberId': id,
            'amount': amount,
            if (note.isNotEmpty) 'note': note,
            if (expectedDebt != null) 'expectedDebt': expectedDebt,
            if (fundingAccount != null) 'fundingAccount': fundingAccount,
            if (priorDebt) 'priorDebt': true,
          }, idempotencyKey: opId));

  Future<void> charge(String id, double amount,
          {required String opId, String note = ''}) =>
      write(() => repos.finance.charge({
            'subscriberId': id,
            'amount': amount,
            if (note.isNotEmpty) 'note': note,
          }, idempotencyKey: opId));

  Future<void> activation(String id, double amount,
          {required String opId,
          required bool paid,
          String chargeNote = '',
          String? payNote,
          double? portalCost,
          String? username}) =>
      write(() => repos.finance.activation({
            'subscriptionId': id,
            'amount': amount,
            'paid': paid,
            'chargeNote': chargeNote,
            if (payNote != null) 'payNote': payNote,
            if (portalCost != null) 'portalCost': portalCost,
            if (username != null) 'username': username,
          }, idempotencyKey: opId));

  Future<void> expense(String category, double amount,
          {required String opId,
          String note = '',
          String fundingAccount = 'cash',
          DateTime? recordedWall}) =>
      write(() => repos.finance.expense({
            'category': category,
            'amount': amount,
            if (note.isNotEmpty) 'note': note,
            'fundingAccount': fundingAccount,
            if (_stamp(recordedWall) != null) 'occurredAt': _stamp(recordedWall),
          }, idempotencyKey: opId));

  Future<void> rebate(double amount, String forMonth,
          {required String opId,
          String note = '',
          String? fundingAccount,
          DateTime? recordedWall}) =>
      write(() => repos.finance.rebate({
            'amount': amount,
            'forMonth': forMonth,
            if (note.isNotEmpty) 'note': note,
            if (fundingAccount != null) 'fundingAccount': fundingAccount,
            if (_stamp(recordedWall) != null) 'occurredAt': _stamp(recordedWall),
          }, idempotencyKey: opId));

  Future<void> removeEntry(String rowUid, String reason,
          {required String opId}) =>
      write(() => repos.finance
          .removeEntry(rowUid, reason, idempotencyKey: opId));

  Future<void> reverse(String rowUid, String reason, {required String opId}) =>
      write(() => repos.finance.reversal(
          {'targetRowUid': rowUid, 'reason': reason},
          idempotencyKey: opId));

  Future<void> ownerEntry(String kind, double amount, String date,
          {required String opId,
          String note = '',
          bool cashAffected = true}) =>
      write(() => repos.finance.ownerEntry({
            'kind': kind,
            'amount': amount,
            'date': date,
            'note': note,
            'cashAffected': cashAffected,
          }, idempotencyKey: opId));

  Future<void> ownerSettlement(
          {required String opId,
          double? amount,
          bool full = false,
          String? date,
          bool alreadyDeducted = false,
          String note = ''}) =>
      write(() => repos.finance.ownerSettlement({
            if (amount != null) 'amount': amount,
            'full': full,
            if (date != null) 'date': date,
            'alreadyDeducted': alreadyDeducted,
            'note': note,
          }, idempotencyKey: opId));

  Future<void> voidOwnerEntry(String id, String reason,
          {required String opId}) =>
      write(() =>
          repos.finance.voidOwnerEntry(id, reason, idempotencyKey: opId));

  Future<void> archivedCollection(String id, double amount,
          {required String opId,
          required String archiveCycleId,
          String? fundingAccount}) =>
      write(() => repos.finance.archivedDebtCollection({
            'subscriberId': id,
            'amount': amount,
            'archiveCycleId': archiveCycleId,
            if (fundingAccount != null) 'fundingAccount': fundingAccount,
          }, idempotencyKey: opId));

  Future<void> closeCycle(
          {required String expectedFrom,
          required double ownerDue,
          required double ownerPaid,
          String note = '',
          required String opId}) =>
      write(() => repos.finance.closeCycle({
            'expectedFrom': expectedFrom,
            'ownerDue': ownerDue,
            'ownerPaid': ownerPaid,
            'note': note,
          }, idempotencyKey: opId));

  Future<void> reconcile(String step, Map<String, Object?> body,
          {required String opId}) =>
      write(() => repos.finance.reconcile(step, body, idempotencyKey: opId));

  Future<void> smartWork(Map<String, Object?> body, {required String opId}) =>
      write(() => repos.finance.smartWork(body, idempotencyKey: opId));

  Future<void> adjustDebt(String id, double target,
          {required String opId, String note = '', double? expectedDebt}) =>
      write(() => repos.finance.adjustDebt({
            'subscriberId': id,
            'target': target,
            if (note.isNotEmpty) 'note': note,
            if (expectedDebt != null) 'expectedDebt': expectedDebt,
          }, idempotencyKey: opId));

  Future<void> settleCredit(String customerId, double amount,
          {required String opId}) =>
      write(() => repos.finance
          .settleCredit(customerId, amount, idempotencyKey: opId));

  Future<void> setPromise(String id, String? day, String name,
          {required String opId}) =>
      write(() => repos.finance
          .setPromise(id, day, name: name, idempotencyKey: opId));

  Future<void> setMergePolicy(String id, String? policy,
          {required String opId}) =>
      write(() => repos.finance
          .setMergePolicy(id, policy, idempotencyKey: opId));

  /// إعداد مشترك بين الجهازين (يُقرأ إصداره الحالي لقفل التزامن).
  Future<void> setSharedSetting(String key, Object? value,
          {required String opId}) =>
      write(() async {
        final path = '/api/v1/settings/${Uri.encodeComponent(key)}';
        var revision = 0;
        try {
          final current = await repos.client.get(path);
          revision = (current['revision'] as num?)?.toInt() ?? 0;
        } on CentralApiException catch (error) {
          if (error.status != 404) rethrow;
        }
        await repos.client.put(path,
            body: {'value': value, 'expectedRevision': revision},
            idempotencyKey: opId);
      });
}

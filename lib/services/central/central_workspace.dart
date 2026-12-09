import '../../core/i18n.dart';
import 'package:flutter/foundation.dart';

import 'central_api_client.dart';
import 'central_app_ops.dart';
import 'central_read_cache.dart';
import 'central_repositories.dart';
import 'inventory_api.dart';
import 'messaging_api.dart';

/// قراءة وكتابة قسم من السيرفر المركزي (مخزون/مبيعات/واتساب…) للواجهات.
///
/// - القراءة من السيرفر، وعند انقطاعه من المخبأ المشفّر مع [stale]/[fetchedAt].
/// - لا كتابة أبداً والبيانات قديمة أو السيرفر غير متاح (يفشل مغلقاً بنص عربي).
/// - لا حالة تشغيلية محلية: كل شيء يأتي من السيرفر في كل قراءة.
class CentralWorkspace extends ChangeNotifier {
  CentralWorkspace(this.repos);

  final CentralRepositories repos;

  bool stale = false;
  DateTime? fetchedAt;

  /// قراءة JSON. عند الانقطاع بلا مخبأ يُرمى خطأ عربي.
  Future<Map<String, dynamic>> read(String path,
      {Map<String, String>? query}) async {
    try {
      final cache = repos.cache;
      if (cache != null) {
        final CentralRead r = await cache.get(repos.client, path, query: query);
        _mark(r.fromCache, r.fetchedAt);
        return r.data;
      }
      final data = await repos.client.get(path, query: query);
      _mark(false, DateTime.now().toUtc());
      return data;
    } on CentralApiUnreachable {
      _mark(true, fetchedAt);
      throw StateError('السيرفر المركزي غير متاح ولا توجد نسخة محفوظة لهذا العرض.');
    } on CentralApiException catch (e) {
      throw StateError(e.status == 401
          ? 'انتهت الجلسة. أعد الدخول أو الاقتران.'
          : e.message);
    }
  }

  void _mark(bool fromCache, DateTime? at) {
    if (stale != fromCache || fetchedAt != at) {
      stale = fromCache;
      fetchedAt = at;
      notifyListeners();
    }
  }

  /// كتابة: ترفض مع قراءة قديمة، وتتحقق من السيرفر قبل الإرسال.
  Future<T> write<T>(Future<T> Function() run) async {
    if (stale) {
      throw StateError(
          'البيانات المعروضة غير محدّثة (السيرفر المركزي غير متاح). لا كتابة حتى عودته.');
    }
    return CentralAppOps(repos).write(run);
  }
}

/// المخزون والمبيعات والمشتريات والجرد والمرتجعات والضمان.
class CentralInventory {
  CentralInventory(this.space) : api = space.repos.inventory;

  final CentralWorkspace space;
  final InventoryApi api;

  /// يجلب كل الأصناف صفحةً صفحة (الخادم يحدّ الصفحة بـ200) حتى يستوفي `total`
  /// أو تنتهي الصفحات؛ لا اقتطاع صامت عند المخزون الكبير.
  Future<List<Map<String, dynamic>>> products({String query = ''}) async {
    final all = <Map<String, dynamic>>[];
    final seen = <String>{};
    var offset = 0;
    for (var pages = 0;; pages++) {
      if (pages >= _maxPages) throw StateError(Tr.t('استجابة ترقيم غير صالحة من السيرفر'));
      final page = await space.read('/api/v1/inventory/products', query: {
        if (query.trim().isNotEmpty) 'q': query.trim(),
        'limit': '200',
        'offset': '$offset',
      });
      final items = _items(page);
      _requireFresh(items, seen, 'id');
      all.addAll(items);
      final total = (page['total'] as num?)?.toInt();
      offset += items.length;
      if (items.isEmpty || items.length < 200 || (total != null && offset >= total)) break;
    }
    return all;
  }

  /// حدّ أمان: 500 صفحة (100 ألف صنف). أي ترقيم لا ينتهي قبله خلل في السيرفر لا يُحتمل.
  static const int _maxPages = 500;

  /// صفحة تعيد عناصر سبق جلبها = السيرفر يتجاهل `offset`؛ نرفض بدل الدوران بلا نهاية وتضخّم الذاكرة.
  void _requireFresh(List<Map<String, dynamic>> items, Set<String> seen, String key) {
    for (final m in items) {
      final id = m[key] ?? m['id'];
      if (id != null && !seen.add('$id')) {
        throw StateError(Tr.t('استجابة ترقيم غير صالحة من السيرفر'));
      }
    }
  }

  /// أرصدة المخزون كاملة بصفحات من 500.
  Future<List<Map<String, dynamic>>> stock() async {
    final all = <Map<String, dynamic>>[];
    final seen = <String>{};
    var offset = 0;
    for (var pages = 0;; pages++) {
      if (pages >= _maxPages) throw StateError(Tr.t('استجابة ترقيم غير صالحة من السيرفر'));
      final items = _items(await space.read('/api/v1/inventory/stock',
          query: {'limit': '500', 'offset': '$offset'}));
      _requireFresh(items, seen, 'productId');
      all.addAll(items);
      offset += items.length;
      if (items.length < 500) break;
    }
    return all;
  }

  /// بحث الوحدات بالسيريال أو MAC (خادمياً).
  Future<List<Map<String, dynamic>>> units(String q) async => _items(
      await space.read('/api/v1/inventory/units', query: {'q': q.trim(), 'limit': '50'}));

  /// فحص مسبق للتكرار: أي سيريال/ماك من [values] موجود فعلاً (مطابقة تامة).
  /// يعيد القيم بأحرف كبيرة وبلا فواصل للماك. المنع النهائي يبقى على السيرفر.
  Future<Set<String>> existingIdentifiers(Iterable<String> values) async {
    String norm(String v) => v.toUpperCase().replaceAll(RegExp(r'[:\-. ]'), '');
    final found = <String>{};
    for (final raw in values) {
      final v = raw.trim();
      if (v.isEmpty) continue;
      final want = norm(v);
      for (final u in await units(v)) {
        if (norm('${u['serial'] ?? ''}') == want) found.add(v.toUpperCase());
        if (u['mac'] != null && norm('${u['mac']}') == want) found.add(v.toUpperCase());
      }
    }
    return found;
  }

  Future<List<Map<String, dynamic>>> invoices({String? kind}) async =>
      _items(await space.read('/api/v1/inventory/invoices',
          query: {if (kind != null) 'kind': kind, 'limit': '100'}));

  Future<Map<String, dynamic>> tradeSummary() =>
      space.read('/api/v1/inventory/trade-summary');

  Future<List<Map<String, dynamic>>> warrantyClaims({String? status}) async =>
      _items(await space.read('/api/v1/inventory/warranty-claims',
          query: {if (status != null) 'status': status}));

  static List<Map<String, dynamic>> _items(Map<String, dynamic> data) => [
        for (final i in (data['items'] as List? ?? const []))
          if (i is Map) Map<String, dynamic>.from(i)
      ];

  Future<Map<String, dynamic>> createProduct(Map<String, Object?> body,
          {required String opId}) =>
      space.write(() => api.createProduct(body, idempotencyKey: opId));

  Future<Map<String, dynamic>> receive(Map<String, Object?> body,
          {required String opId}) =>
      space.write(() => api.receipt(body, idempotencyKey: opId));

  Future<Map<String, dynamic>> issue(Map<String, Object?> body,
          {required String opId}) =>
      space.write(() => api.issue(body, idempotencyKey: opId));

  Future<Map<String, dynamic>> count(Map<String, Object?> body,
          {required String opId}) =>
      space.write(() => api.count(body, idempotencyKey: opId));

  Future<Map<String, dynamic>> countProposals({String? status}) =>
      api.countProposals(status: status);

  Future<Map<String, dynamic>> decideCount(String id, bool approve,
          {String? note, required String opId}) =>
      space.write(() => api.decideCount(id, approve, note: note, idempotencyKey: opId));

  Future<Map<String, dynamic>> purchase(Map<String, Object?> body,
          {required String opId}) =>
      space.write(() => api.purchaseInvoice(body, idempotencyKey: opId));

  Future<Map<String, dynamic>> sale(Map<String, Object?> body,
          {required String opId}) =>
      space.write(() => api.saleInvoice(body, idempotencyKey: opId));

  Future<Map<String, dynamic>> returnInvoice(String id, Map<String, Object?> body,
          {required String opId}) =>
      space.write(() => api.invoiceReturn(id, body, idempotencyKey: opId));

  Future<Map<String, dynamic>> openWarranty(Map<String, Object?> body,
          {required String opId}) =>
      space.write(() => api.openWarrantyClaim(body, idempotencyKey: opId));
}

/// الواتساب والرسائل عبر السيرفر (الإرسال من السيرفر وحده).
class CentralMessaging {
  CentralMessaging(this.space) : api = space.repos.messaging;

  final CentralWorkspace space;
  final MessagingApi api;

  Future<Map<String, dynamic>> state() => space.read('/api/v1/messaging/state');

  Future<Map<String, dynamic>> outbox({bool pending = true}) =>
      space.read('/api/v1/messaging/outbox',
          query: {'pending': '$pending', 'limit': '100', 'offset': '0'});

  Future<Map<String, dynamic>> send(String opId, {required String key}) =>
      space.write(() => api.send(opId, idempotencyKey: key));

  Future<Map<String, dynamic>> cancel(String opId, {required String key}) =>
      space.write(() => api.cancel(opId, idempotencyKey: key));

  Future<Map<String, dynamic>> emergencyStop(Map<String, Object?> body,
          {required String key}) =>
      space.write(() => api.emergencyStop(body, idempotencyKey: key));
}

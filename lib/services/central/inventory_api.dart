import 'central_api_client.dart';
import 'central_reachability.dart';

/// المخزون والفوترة عبر السيرفر المركزي (نفس مسارات CS6).
class InventoryApi {
  InventoryApi(this.client, {this.reachability});

  final CentralApiClient client;
  final CentralReachability? reachability;

  Future<Map<String, dynamic>> products(
          {String query = '', int limit = 50, int offset = 0}) =>
      client.get('/api/v1/inventory/products', query: {
        if (query.trim().isNotEmpty) 'q': query.trim(),
        'limit': '$limit',
        'offset': '$offset',
      });

  /// [collection] = `suppliers` أو `customers`.
  Future<Map<String, dynamic>> parties(String collection,
          {String query = '', bool includeInactive = false}) =>
      client.get('/api/v1/inventory/$collection', query: {
        if (query.trim().isNotEmpty) 'q': query.trim(),
        if (includeInactive) 'all': '1',
      });

  Future<Map<String, dynamic>> createParty(
          String collection, Map<String, Object?> body,
          {required String idempotencyKey}) =>
      _write('POST', '/api/v1/inventory/$collection', body, idempotencyKey);

  Future<Map<String, dynamic>> updateParty(
          String collection, String id, Map<String, Object?> body,
          {required String idempotencyKey}) =>
      _write('PATCH',
          '/api/v1/inventory/$collection/${Uri.encodeComponent(id)}', body,
          idempotencyKey);

  Future<Map<String, dynamic>> invoiceCharges(String invoiceId) => client.get(
      '/api/v1/inventory/invoices/${Uri.encodeComponent(invoiceId)}/charges');

  Future<Map<String, dynamic>> payCharge(
          String chargeId, Map<String, Object?> body,
          {required String idempotencyKey}) =>
      _write(
          'POST',
          '/api/v1/inventory/charges/${Uri.encodeComponent(chargeId)}/payments',
          body,
          idempotencyKey);

  Future<Map<String, dynamic>> product(String id) =>
      client.get('/api/v1/inventory/products/${Uri.encodeComponent(id)}');

  Future<Map<String, dynamic>> stock({int limit = 100}) =>
      client.get('/api/v1/inventory/stock', query: {'limit': '$limit'});

  Future<Map<String, dynamic>> units({String? productId, String? status}) =>
      client.get('/api/v1/inventory/units', query: {
        if (productId != null) 'productId': productId,
        if (status != null) 'status': status,
      });

  Future<Map<String, dynamic>> movements(String productId) =>
      client.get('/api/v1/inventory/movements',
          query: {'productId': productId});

  Future<Map<String, dynamic>> createProduct(Map<String, Object?> body,
          {required String idempotencyKey}) =>
      _write('POST', '/api/v1/inventory/products', body, idempotencyKey);

  Future<Map<String, dynamic>> updateProduct(
          String id, Map<String, Object?> body,
          {required String idempotencyKey}) =>
      _write('PATCH', '/api/v1/inventory/products/${Uri.encodeComponent(id)}',
          body, idempotencyKey);

  Future<Map<String, dynamic>> receipt(Map<String, Object?> body,
          {required String idempotencyKey}) =>
      _write('POST', '/api/v1/inventory/receipts', body, idempotencyKey);

  Future<Map<String, dynamic>> issue(Map<String, Object?> body,
          {required String idempotencyKey}) =>
      _write('POST', '/api/v1/inventory/issues', body, idempotencyKey);

  Future<Map<String, dynamic>> count(Map<String, Object?> body,
          {required String idempotencyKey}) =>
      _write('POST', '/api/v1/inventory/counts', body, idempotencyKey);

  Future<Map<String, dynamic>> countProposals({String? status}) =>
      client.get('/api/v1/inventory/counts/proposals',
          query: {if (status != null) 'status': status});

  Future<Map<String, dynamic>> decideCount(String id, bool approve,
          {String? note, required String idempotencyKey}) =>
      _write(
          'POST',
          '/api/v1/inventory/counts/proposals/${Uri.encodeComponent(id)}/decision',
          {'approve': approve, if (note != null) 'note': note},
          idempotencyKey);

  Future<Map<String, dynamic>> purchaseInvoice(Map<String, Object?> body,
          {required String idempotencyKey}) =>
      _write('POST', '/api/v1/inventory/purchase-invoices', body,
          idempotencyKey);

  Future<Map<String, dynamic>> saleInvoice(Map<String, Object?> body,
          {required String idempotencyKey}) =>
      _write('POST', '/api/v1/inventory/sale-invoices', body, idempotencyKey);

  Future<Map<String, dynamic>> invoices(
          {String? kind, int limit = 50, int offset = 0}) =>
      client.get('/api/v1/inventory/invoices', query: {
        if (kind != null) 'kind': kind,
        'limit': '$limit',
        'offset': '$offset',
      });

  Future<Map<String, dynamic>> invoice(String id) =>
      client.get('/api/v1/inventory/invoices/${Uri.encodeComponent(id)}');

  Future<Map<String, dynamic>> invoiceReturn(
          String id, Map<String, Object?> body,
          {required String idempotencyKey}) =>
      _write(
          'POST',
          '/api/v1/inventory/invoices/${Uri.encodeComponent(id)}/returns',
          body,
          idempotencyKey);

  Future<Map<String, dynamic>> invoicePayment(
          String id, Map<String, Object?> body,
          {required String idempotencyKey}) =>
      _write(
          'POST',
          '/api/v1/inventory/invoices/${Uri.encodeComponent(id)}/payments',
          body,
          idempotencyKey);

  Future<Map<String, dynamic>> tradeSummary() =>
      client.get('/api/v1/inventory/trade-summary');

  Future<Map<String, dynamic>> warrantyClaims({String? status}) =>
      client.get('/api/v1/inventory/warranty-claims',
          query: {if (status != null) 'status': status});

  Future<Map<String, dynamic>> openWarrantyClaim(Map<String, Object?> body,
          {required String idempotencyKey}) =>
      _write('POST', '/api/v1/inventory/warranty-claims', body, idempotencyKey);

  Future<Map<String, dynamic>> resolveWarrantyClaim(
          String id, Map<String, Object?> body,
          {required String idempotencyKey}) =>
      _write('PATCH',
          '/api/v1/inventory/warranty-claims/${Uri.encodeComponent(id)}',
          body, idempotencyKey);

  Future<Map<String, dynamic>> _write(
      String method, String path, Map<String, Object?> body,
      String idempotencyKey) async {
    await reachability?.requireOnline();
    return method == 'PATCH'
        ? client.patch(path, body: body, idempotencyKey: idempotencyKey)
        : client.post(path, body: body, idempotencyKey: idempotencyKey);
  }
}

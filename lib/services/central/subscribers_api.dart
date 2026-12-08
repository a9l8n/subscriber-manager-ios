import 'central_api_client.dart';

/// عملاء/مشتركو السيرفر المركزي عبر الـAPI فقط (لا قاعدة موازية على الجهاز).
class SubscribersApi {
  SubscribersApi(this.client);

  final CentralApiClient client;

  Future<Map<String, dynamic>> page({
    String query = '',
    int limit = 50,
    int offset = 0,
  }) =>
      client.get('/api/v1/subscribers', query: {
        if (query.trim().isNotEmpty) 'q': query.trim(),
        'limit': '$limit',
        'offset': '$offset',
      });

  Future<Map<String, dynamic>> profile(String id) =>
      client.get('/api/v1/subscribers/${Uri.encodeComponent(id)}');

  Future<Map<String, dynamic>> operations(String id,
          {int limit = 50, int offset = 0}) =>
      client.get('/api/v1/subscribers/${Uri.encodeComponent(id)}/operations',
          query: {'limit': '$limit', 'offset': '$offset'});

  Future<Map<String, dynamic>> create(Map<String, Object?> body,
          {required String idempotencyKey}) =>
      client.post('/api/v1/subscribers',
          body: body, idempotencyKey: idempotencyKey);

  Future<Map<String, dynamic>> update(
    String id,
    Map<String, Object?> body, {
    required int expectedRevision,
    required String idempotencyKey,
  }) =>
      client.patch('/api/v1/subscribers/${Uri.encodeComponent(id)}',
          body: {...body, 'expectedRevision': expectedRevision},
          idempotencyKey: idempotencyKey);
}

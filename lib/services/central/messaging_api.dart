import 'central_api_client.dart';

/// الواتساب/الإشعارات عبر السيرفر المركزي (البوابة تُحقن على السيرفر فقط).
class MessagingApi {
  MessagingApi(this.client);

  final CentralApiClient client;

  Future<Map<String, dynamic>> state() =>
      client.get('/api/v1/messaging/state');

  Future<Map<String, dynamic>> consent(String subscriberId) =>
      client.get('/api/v1/messaging/consent/${Uri.encodeComponent(subscriberId)}');

  Future<Map<String, dynamic>> setConsent(
          String subscriberId, Map<String, Object?> body,
          {required String idempotencyKey}) =>
      client.put('/api/v1/messaging/consent/${Uri.encodeComponent(subscriberId)}',
          body: body, idempotencyKey: idempotencyKey);

  Future<Map<String, dynamic>> outbox(
          {bool pending = true, int limit = 100, int offset = 0}) =>
      client.get('/api/v1/messaging/outbox', query: {
        'pending': '$pending',
        'limit': '$limit',
        'offset': '$offset',
      });

  Future<Map<String, dynamic>> outboxItem(String opId) =>
      client.get('/api/v1/messaging/outbox/${Uri.encodeComponent(opId)}');

  /// تجهيز رسالة في الطابور الدائم؛ الإرسال خطوة منفصلة صريحة.
  Future<Map<String, dynamic>> prepare(Map<String, Object?> body,
          {required String idempotencyKey}) =>
      client.post('/api/v1/messaging/messages',
          body: body, idempotencyKey: idempotencyKey);

  Future<Map<String, dynamic>> prepareBatch(Map<String, Object?> body,
          {required String idempotencyKey}) =>
      client.post('/api/v1/messaging/messages/batch',
          body: body, idempotencyKey: idempotencyKey);

  Future<Map<String, dynamic>> send(String opId,
          {required String idempotencyKey}) =>
      client.post('/api/v1/messaging/outbox/${Uri.encodeComponent(opId)}/send',
          idempotencyKey: idempotencyKey);

  Future<Map<String, dynamic>> retry(String opId,
          {required String idempotencyKey}) =>
      client.post('/api/v1/messaging/outbox/${Uri.encodeComponent(opId)}/retry',
          idempotencyKey: idempotencyKey);

  Future<Map<String, dynamic>> cancel(String opId,
          {required String idempotencyKey}) =>
      client.post('/api/v1/messaging/outbox/${Uri.encodeComponent(opId)}/cancel',
          idempotencyKey: idempotencyKey);

  Future<Map<String, dynamic>> schedule(String opId, Map<String, Object?> body,
          {required String idempotencyKey}) =>
      client.patch('/api/v1/messaging/outbox/${Uri.encodeComponent(opId)}/schedule',
          body: body, idempotencyKey: idempotencyKey);

  Future<Map<String, dynamic>> cancelStale(
          {required String subscriberId,
          required List<String> eventTypes,
          required String reason,
          required String idempotencyKey}) =>
      client.post('/api/v1/messaging/cancel-stale',
          body: {
            'subscriberId': subscriberId,
            'eventTypes': eventTypes,
            'reason': reason,
          },
          idempotencyKey: idempotencyKey);

  Future<Map<String, dynamic>> emergencyStop(Map<String, Object?> body,
          {required String idempotencyKey}) =>
      client.post('/api/v1/messaging/emergency-stop',
          body: body, idempotencyKey: idempotencyKey);

  Future<Map<String, dynamic>> setQuietHours(Map<String, Object?> body,
          {required String idempotencyKey}) =>
      client.put('/api/v1/messaging/quiet-hours',
          body: body, idempotencyKey: idempotencyKey);

  Future<Map<String, dynamic>> dispatcher() =>
      client.get('/api/v1/messaging/dispatcher');

  Future<Map<String, dynamic>> setDispatcher(Map<String, Object?> body,
          {required String idempotencyKey}) =>
      client.put('/api/v1/messaging/dispatcher',
          body: body, idempotencyKey: idempotencyKey);

  Future<Map<String, dynamic>> dispatcherTick(
          {required String idempotencyKey}) =>
      client.post('/api/v1/messaging/dispatcher/tick',
          idempotencyKey: idempotencyKey);

  Future<Map<String, dynamic>> types() =>
      client.get('/api/v1/messaging/types');

  Future<Map<String, dynamic>> setTypeEnabled(String eventType, bool enabled,
          {required String idempotencyKey}) =>
      client.put('/api/v1/messaging/types/${Uri.encodeComponent(eventType)}',
          body: {'enabled': enabled}, idempotencyKey: idempotencyKey);

  Future<Map<String, dynamic>> templates() =>
      client.get('/api/v1/messaging/templates');

  Future<Map<String, dynamic>> putTemplate(
          String eventType, String variantId, Map<String, Object?> body,
          {required String idempotencyKey}) =>
      client.put(
          '/api/v1/messaging/templates/${Uri.encodeComponent(eventType)}/${Uri.encodeComponent(variantId)}',
          body: body, idempotencyKey: idempotencyKey);

  Future<Map<String, dynamic>> activateTemplate(String eventType,
          Map<String, Object?> body,
          {required String idempotencyKey}) =>
      client.post('/api/v1/messaging/templates/${Uri.encodeComponent(eventType)}/active',
          body: body, idempotencyKey: idempotencyKey);
}

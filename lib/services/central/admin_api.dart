import 'central_api_client.dart';

/// إدارة الأجهزة والتدقيق وحالة السيرفر (تتطلب صلاحية `server.admin` أو القراءة
/// الموافقة على السيرفر؛ العميل لا يقرر الصلاحيات).
class AdminApi {
  AdminApi(this.client);

  final CentralApiClient client;

  Future<Map<String, dynamic>> serverStatus() =>
      client.get('/api/v1/server/status');

  /// رمز اقتران لمرة واحدة؛ [role] مثل `partner`.
  Future<Map<String, dynamic>> pairingCode({required String role}) =>
      client.post('/api/v1/devices/pairing-code', body: {'role': role});

  Future<Map<String, dynamic>> devices() => client.get('/api/v1/devices');

  Future<Map<String, dynamic>> revokeDevice(String deviceId,
          {required String idempotencyKey}) =>
      client.post('/api/v1/devices/${Uri.encodeComponent(deviceId)}/revoke',
          idempotencyKey: idempotencyKey);

  Future<Map<String, dynamic>> audit({int limit = 50, int offset = 0}) =>
      client.get('/api/v1/audit',
          query: {'limit': '$limit', 'offset': '$offset'});
}

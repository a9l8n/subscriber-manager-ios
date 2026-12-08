import 'central_api_client.dart';

/// جلسة السيرفر المركزي كما يعيدها `/api/v1/auth/session` (بلا أسرار إضافية).
class CentralSessionInfo {
  const CentralSessionInfo({
    required this.token,
    required this.deviceId,
    required this.deviceName,
    required this.role,
    required this.permissions,
    this.agentName,
    this.expiresAt,
  });

  final String token;
  final String deviceId;
  final String deviceName;
  final String role;
  final Set<String> permissions;
  final String? agentName;
  final DateTime? expiresAt;

  bool can(String permission) => permissions.contains(permission);

  bool get isOwner => role == 'owner';

  factory CentralSessionInfo.fromJson(Map<String, dynamic> json,
      {required String token}) {
    final device = json['device'] is Map
        ? Map<String, dynamic>.from(json['device'] as Map)
        : const <String, dynamic>{};
    final agent = json['agent'] is Map
        ? Map<String, dynamic>.from(json['agent'] as Map)
        : const <String, dynamic>{};
    final rawPermissions = json['permissions'];
    return CentralSessionInfo(
      token: token,
      deviceId: '${device['id'] ?? ''}',
      deviceName: '${device['name'] ?? ''}',
      role: '${json['role'] ?? 'viewer'}',
      permissions: {
        if (rawPermissions is List)
          for (final permission in rawPermissions) '$permission'
      },
      agentName: agent['agentName']?.toString(),
      expiresAt: DateTime.tryParse('${json['expiresAt'] ?? ''}'),
    );
  }
}

/// مخزن الرمز: القراءة للعميل، والحفظ/المسح لإدارة الجلسة.
/// التنفيذ على الجهاز يوضع في Secure Storage، والاختبارات بالذاكرة.
abstract interface class CentralSessionStore implements CentralTokenStore {
  Future<void> save(String token);
  Future<void> clear();
}

/// سر جهاز الشريك: يُحفظ في Secure Storage بجانب الرمز، ولا يُشارك بين جهازين.
typedef CentralDeviceCredential = ({String deviceId, String secret});

abstract interface class CentralDeviceCredentialStore {
  Future<CentralDeviceCredential?> readCredential();
  Future<void> saveCredential(CentralDeviceCredential? credential);
}

class MemorySessionStore
    implements CentralSessionStore, CentralDeviceCredentialStore {
  MemorySessionStore([this.token]);

  String? token;
  CentralDeviceCredential? credential;

  @override
  Future<CentralDeviceCredential?> readCredential() async => credential;

  @override
  Future<void> saveCredential(CentralDeviceCredential? value) async {
    credential = value;
  }

  @override
  Future<String?> read() async => token;

  @override
  Future<void> save(String token) async {
    this.token = token;
  }

  @override
  Future<void> clear() async {
    token = null;
  }
}

/// إدارة الجلسات والصلاحيات على العميل: تسجيل الدخول/الاقتران يحفظان الرمز،
/// والصلاحيات تأتي من السيرفر ولا تُخمَّن محلياً.
class CentralSessionService {
  CentralSessionService(
      {required this.client, required this.store, this.onSessionChanged});

  final CentralApiClient client;
  final CentralSessionStore store;

  /// عند الدخول أو الاقتران أو الخروج: ما قُرئ بالجلسة السابقة يُمسح.
  final Future<void> Function()? onSessionChanged;

  Future<CentralSessionInfo> login({
    required String username,
    required String password,
    required String deviceName,
    String platform = 'unknown',
    String? deviceId,
  }) async {
    final data = await client.post('/api/v1/auth/login', body: {
      'username': username,
      'password': password,
      'deviceName': deviceName,
      'platform': platform,
      if (deviceId != null) 'deviceId': deviceId,
    });
    return _persist(data);
  }

  Future<CentralSessionInfo> pair({
    required String code,
    required String deviceName,
    String platform = 'unknown',
  }) async {
    final data = await client.post('/api/v1/auth/pair', body: {
      'code': code,
      'deviceName': deviceName,
      'platform': platform,
    });
    return _persist(data);
  }

  /// الجلسة الحالية من السيرفر: مصدر الصلاحيات الوحيد.
  Future<CentralSessionInfo> current() async {
    final token = await store.read();
    if (token == null || token.isEmpty) {
      throw const CentralApiException(401, 'unauthenticated', 'لا توجد جلسة');
    }
    try {
      final data = await client.get('/api/v1/auth/session');
      return CentralSessionInfo.fromJson(data, token: token);
    } on CentralApiException catch (error) {
      if (!error.isUnauthorized) rethrow;
      final renewed = await renew();
      if (renewed == null) rethrow;
      return renewed;
    }
  }

  /// جلسة جديدة لنفس الجهاز. null = لا سر محفوظاً لهذا الجهاز.
  Future<CentralSessionInfo?> renew() async {
    final credentials = _credentials;
    final credential = await credentials?.readCredential();
    if (credential == null) return null;
    final Map<String, dynamic> data;
    try {
      data = await client.post('/api/v1/auth/renew', body: {
        'deviceId': credential.deviceId,
        'deviceSecret': credential.secret,
      });
    } on CentralApiException catch (error) {
      if (error.code == 'invalid_device_credential') {
        await credentials!.saveCredential(null);
        await store.clear();
        await onSessionChanged?.call();
      }
      rethrow;
    }
    final token = '${data['token'] ?? ''}';
    if (token.isEmpty) {
      throw const CentralApiException(
          500, 'invalid_response', 'السيرفر لم يعد رمز جلسة');
    }
    await store.save(token);
    return CentralSessionInfo.fromJson(data, token: token);
  }

  CentralDeviceCredentialStore? get _credentials {
    final value = store;
    return value is CentralDeviceCredentialStore
        ? value as CentralDeviceCredentialStore
        : null;
  }

  Future<void> logout() async {
    try {
      await client.post('/api/v1/auth/logout');
    } finally {
      await _credentials?.saveCredential(null);
      await store.clear();
      await onSessionChanged?.call();
    }
  }

  Future<CentralSessionInfo> _persist(Map<String, dynamic> data) async {
    final token = '${data['token'] ?? ''}';
    if (token.isEmpty) {
      throw const CentralApiException(
          500, 'invalid_response', 'السيرفر لم يعد رمز جلسة');
    }
    await onSessionChanged?.call();
    await store.save(token);
    final info = CentralSessionInfo.fromJson(data, token: token);
    final secret = data['deviceSecret'];
    await _credentials?.saveCredential(secret is String && secret.isNotEmpty
        ? (deviceId: info.deviceId, secret: secret)
        : null);
    return info;
  }
}

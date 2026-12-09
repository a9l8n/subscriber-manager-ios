import 'dart:convert';
import 'dart:typed_data';

import 'package:flutter_secure_storage/flutter_secure_storage.dart';

import 'central_session.dart';

/// رمز الجلسة وسر الجهاز في التخزين المحمي للنظام (Keychain/Keystore/DPAPI).
///
/// لا تُزامَن بين الأجهزة ولا تُكتب في إعدادات أو نسخ احتياطية: لكل جهاز هويته.
/// قيمة سر تالفة تُعامل كغياب، فيُطلب اقتران جديد بدل التخمين.
class SecureCentralSessionStore
    implements CentralSessionStore, CentralDeviceCredentialStore {
  const SecureCentralSessionStore([
    this._storage = const FlutterSecureStorage(
      iOptions: IOSOptions(
        accessibility: KeychainAccessibility.first_unlock_this_device,
        synchronizable: false,
      ),
    ),
  ]);

  static const String tokenKey = 'milanoCentralTokenV1';
  static const String pinPrefix = 'milanoCentralPinV1:';
  static const String credentialKey = 'milanoCentralDeviceV1';

  final FlutterSecureStorage _storage;

  /// شهادة السيرفر المثبّتة (DER) لكل `host:port`؛ لا تُزامَن ولا تُنسخ.
  Future<Uint8List?> readPin(String hostPort) async {
    final raw = await _storage.read(key: '$pinPrefix$hostPort');
    if (raw == null || raw.isEmpty) return null;
    try {
      return Uint8List.fromList(base64Decode(raw));
    } on FormatException {
      return null;
    }
  }

  Future<void> savePin(String hostPort, Uint8List der) =>
      _storage.write(key: '$pinPrefix$hostPort', value: base64Encode(der));

  Future<void> clearPin(String hostPort) =>
      _storage.delete(key: '$pinPrefix$hostPort');

  @override
  Future<String?> read() => _storage.read(key: tokenKey);

  @override
  Future<void> save(String token) =>
      _storage.write(key: tokenKey, value: token);

  @override
  Future<void> clear() => _storage.delete(key: tokenKey);

  @override
  Future<CentralDeviceCredential?> readCredential() async {
    final raw = await _storage.read(key: credentialKey);
    if (raw == null) return null;
    try {
      final value = jsonDecode(raw);
      if (value is Map) {
        final deviceId = '${value['deviceId'] ?? ''}';
        final secret = '${value['secret'] ?? ''}';
        if (deviceId.isNotEmpty && secret.isNotEmpty) {
          return (deviceId: deviceId, secret: secret);
        }
      }
    } on FormatException {
      return null;
    }
    return null;
  }

  @override
  Future<void> saveCredential(CentralDeviceCredential? credential) =>
      credential == null
          ? _storage.delete(key: credentialKey)
          : _storage.write(
              key: credentialKey,
              value: jsonEncode({
                'deviceId': credential.deviceId,
                'secret': credential.secret,
              }));
}

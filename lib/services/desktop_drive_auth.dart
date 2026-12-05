import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math';

import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:http/http.dart' as http;
import 'package:url_launcher/url_launcher.dart';

/// ربط Google Drive على الويندوز (حيث لا يدعم google_sign_in): تسجيل دخول عبر المتصفح
/// برابط رجوع محلي (loopback) ثم تجديد التوكن تلقائياً بـ refresh token محفوظ بشكل آمن.
/// يحتاج «معرّف عميل» من نوع Desktop app من Google Cloud، يُدخله المستخدم مرة واحدة.
class DesktopDriveAuth {
  DesktopDriveAuth._();
  static final DesktopDriveAuth instance = DesktopDriveAuth._();

  static const _scope = 'https://www.googleapis.com/auth/drive.file https://www.googleapis.com/auth/drive.appdata openid email';
  static const _storage = FlutterSecureStorage();
  static const _kId = 'driveDesktopClientId';
  static const _kSecret = 'driveDesktopClientSecret';
  static const _kRefresh = 'driveDesktopRefresh';

  String? _access;
  DateTime _expires = DateTime.fromMillisecondsSinceEpoch(0);

  Future<bool> hasClient() async =>
      ((await _storage.read(key: _kId)) ?? '').isNotEmpty &&
      ((await _storage.read(key: _kSecret)) ?? '').isNotEmpty;

  Future<String> savedClientId() async => (await _storage.read(key: _kId)) ?? '';

  Future<void> saveClient(String id, String secret) async {
    await _storage.write(key: _kId, value: id.trim());
    await _storage.write(key: _kSecret, value: secret.trim());
  }

  Future<void> signOut() async {
    await _storage.delete(key: _kRefresh);
    _access = null;
  }

  /// يفتح المتصفح لتسجيل الدخول ويرجع بريد الحساب
  Future<String> signIn() async {
    final id = await _storage.read(key: _kId) ?? '';
    final secret = await _storage.read(key: _kSecret) ?? '';
    if (id.isEmpty || secret.isEmpty) {
      throw const FormatException(
          'أدخل معرّف العميل وسرّه (Desktop app) من إعدادات النسخ أولاً');
    }
    final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    try {
      final redirect = 'http://127.0.0.1:${server.port}';
      final state = _random(24);
      final url = Uri.https('accounts.google.com', '/o/oauth2/v2/auth', {
        'client_id': id,
        'redirect_uri': redirect,
        'response_type': 'code',
        'scope': _scope,
        'access_type': 'offline',
        'prompt': 'consent',
        'state': state,
      });
      if (!await launchUrl(url, mode: LaunchMode.externalApplication)) {
        throw const FormatException('ما نجح فتح المتصفح لتسجيل الدخول');
      }
      final request = await server.first.timeout(const Duration(minutes: 3));
      final params = request.uri.queryParameters;
      request.response
        ..headers.contentType = ContentType.html
        ..write('<html dir="rtl"><meta charset="utf-8"><body style="font-family:sans-serif;'
            'text-align:center;margin-top:80px"><h2>تم ربط Google Drive</h2>'
            '<p>يمكنك إغلاق هذه الصفحة والرجوع إلى التطبيق.</p></body></html>');
      await request.response.close();
      if (params['state'] != state || params['code'] == null) {
        throw const FormatException('لم يكتمل تسجيل الدخول إلى Google');
      }
      final response = await http.post(
        Uri.https('oauth2.googleapis.com', '/token'),
        body: {
          'code': params['code']!,
          'client_id': id,
          'client_secret': secret,
          'redirect_uri': redirect,
          'grant_type': 'authorization_code',
        },
      ).timeout(const Duration(seconds: 30));
      final data = jsonDecode(response.body) as Map<String, dynamic>;
      if (response.statusCode != 200) {
        throw FormatException('رفض Google الطلب: ${data['error'] ?? response.statusCode}');
      }
      _remember(data);
      final refresh = '${data['refresh_token'] ?? ''}';
      if (refresh.isEmpty) {
        throw const FormatException('Google ما رجّع رمز التجديد؛ جرّب مرة ثانية');
      }
      await _storage.write(key: _kRefresh, value: refresh);
      return _emailFrom('${data['id_token'] ?? ''}');
    } finally {
      await server.close(force: true);
    }
  }

  /// توكن صالح (يُجدَّد تلقائياً). null إذا لم يُربط حساب ولم يُسمح بالنافذة.
  Future<String?> accessToken({required bool allowPrompt}) async {
    if (_access != null && DateTime.now().isBefore(_expires)) return _access;
    final refresh = await _storage.read(key: _kRefresh);
    if (refresh == null || refresh.isEmpty) {
      if (!allowPrompt) return null;
      await signIn();
      return _access;
    }
    final id = await _storage.read(key: _kId) ?? '';
    final secret = await _storage.read(key: _kSecret) ?? '';
    final response = await http.post(
      Uri.https('oauth2.googleapis.com', '/token'),
      body: {
        'client_id': id,
        'client_secret': secret,
        'refresh_token': refresh,
        'grant_type': 'refresh_token',
      },
    ).timeout(const Duration(seconds: 30));
    if (response.statusCode != 200) {
      if (allowPrompt) {
        await signIn();
        return _access;
      }
      return null;
    }
    _remember(jsonDecode(response.body) as Map<String, dynamic>);
    return _access;
  }

  void _remember(Map<String, dynamic> data) {
    _access = '${data['access_token'] ?? ''}';
    final secs = (data['expires_in'] as num?)?.toInt() ?? 3000;
    _expires = DateTime.now().add(Duration(seconds: secs - 60));
  }

  String _emailFrom(String idToken) {
    try {
      final payload = idToken.split('.')[1];
      final json = utf8.decode(base64Url.decode(base64Url.normalize(payload)));
      return '${(jsonDecode(json) as Map)['email'] ?? 'Google Drive'}';
    } catch (_) {
      return 'Google Drive';
    }
  }

  String _random(int n) {
    const chars = 'abcdefghijklmnopqrstuvwxyz0123456789';
    final r = Random.secure();
    return List.generate(n, (_) => chars[r.nextInt(chars.length)]).join();
  }
}

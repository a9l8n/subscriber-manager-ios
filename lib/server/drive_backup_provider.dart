import 'dart:convert';
import 'dart:io';

import 'package:http/http.dart' as http;

import '../data/backup/backup_queue.dart';
import '../services/drive_backup_store.dart';

/// رفع النسخ **المشفّرة** إلى Google Drive من السيرفر. إضافة فقط: لا حذف ولا
/// استبدال. **غير مؤهّل** مع حساب Google حقيقي.
class DriveBackupProvider implements CloudBackupProvider {
  DriveBackupProvider({
    required this.clientId,
    required this.clientSecret,
    required this.refreshToken,
    http.Client? client,
    DateTime Function()? now,
  })  : _client = client ?? http.Client(),
        _now = now ?? DateTime.now;

  /// بادئة مختلفة عن نسخ التطبيق حتى لا تظهر في قائمة استعادته.
  static const String prefix = 'milano-server-';

  final String clientId;
  final String clientSecret;
  final String refreshToken;
  final http.Client _client;
  final DateTime Function() _now;

  String? _access;
  DateTime _expires = DateTime.fromMillisecondsSinceEpoch(0);

  @override
  String get name => 'google-drive';

  /// ملف `{client_id, client_secret, refresh_token}`.
  factory DriveBackupProvider.fromJson(String source, {http.Client? client}) {
    final json = jsonDecode(source);
    String field(String key) {
      final value = json is Map ? '${json[key] ?? ''}'.trim() : '';
      if (value.isEmpty) {
        throw const FormatException('ملف اعتماد Drive غير مكتمل');
      }
      return value;
    }

    return DriveBackupProvider(
      clientId: field('client_id'),
      clientSecret: field('client_secret'),
      refreshToken: field('refresh_token'),
      client: client,
    );
  }

  /// null إن لم يُعيَّن `MILANO_DRIVE_CREDENTIALS` (مسار الملف).
  static Future<DriveBackupProvider?> fromEnvironment(
      Map<String, String> environment) async {
    final path = (environment['MILANO_DRIVE_CREDENTIALS'] ?? '').trim();
    if (path.isEmpty) return null;
    return DriveBackupProvider.fromJson(await File(path).readAsString());
  }

  Future<DriveBackupStore> _store() async {
    if (_access == null || !_now().isBefore(_expires)) {
      final response = await _client.post(
        Uri.https('oauth2.googleapis.com', '/token'),
        body: {
          'client_id': clientId,
          'client_secret': clientSecret,
          'refresh_token': refreshToken,
          'grant_type': 'refresh_token',
        },
      ).timeout(const Duration(seconds: 30));
      final json = response.statusCode == 200
          ? jsonDecode(response.body) as Map
          : const {};
      final token = '${json['access_token'] ?? ''}';
      if (token.isEmpty) {
        throw StateError('تعذّر تجديد تفويض Drive (${response.statusCode})');
      }
      final seconds = (json['expires_in'] as num?)?.toInt() ?? 3600;
      _access = token;
      _expires = _now().add(Duration(seconds: seconds - 60));
    }
    return DriveBackupStore(_client, _access!);
  }

  static String _fileName(String backupId) => '$prefix$backupId.json';

  /// المرجع معرّف ملف Drive، أو معرّف النسخة قبل أول رفع (بحث بالاسم، فلا
  /// يتكرر الرفع بعد انقطاع).
  @override
  Future<String?> download(String providerRef) async {
    final store = await _store();
    final id = providerRef.startsWith('bk-')
        ? await store.findByName(_fileName(providerRef))
        : providerRef;
    return id == null ? null : store.download(id);
  }

  @override
  Future<String> upload({
    required String backupId,
    required String content,
    required String sha256,
  }) async {
    final store = await _store();
    final existing = await store.findByName(_fileName(backupId));
    if (existing != null) return existing;
    return store.uploadFile(_fileName(backupId), content);
  }
}

import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:google_sign_in/google_sign_in.dart';
import 'package:http/http.dart' as http;
import 'package:shared_preferences/shared_preferences.dart';

import 'desktop_drive_auth.dart';

/// Google Drive backup on Android/iOS and iCloud Documents on iOS.
/// OAuth access tokens are kept only in memory and are never written to disk.
class CloudBackupService extends ChangeNotifier {
  CloudBackupService._();
  static final CloudBackupService instance = CloudBackupService._();

  static const _webClientId =
      '62463972942-b3550emqbscpbomlrhld1queiouci8cp.apps.googleusercontent.com';
  static const _iosClientId =
      '62463972942-me29ccrhmnnhhhqev8mcum0tk5p1355n.apps.googleusercontent.com';
  static const _driveScope = 'https://www.googleapis.com/auth/drive.file';
  static const _backupName = 'wakeel-app-backup.json';
  static const _icloudChannel = MethodChannel(
    'com.subscribermanager.app/icloud_backup',
  );

  final GoogleSignIn _google = GoogleSignIn.instance;
  GoogleSignInAccount? _account;
  bool _initialized = false;
  bool uploading = false;
  String? lastSuccess;
  String? lastError;
  Timer? _pendingUpload;
  String? _lastUploadedJson;
  String? _knownDriveFileId;

  /// الويندوز: ربط Drive عبر المتصفح (google_sign_in لا يدعمه)
  bool get _desktop => !kIsWeb && Platform.isWindows;

  Future<void> initialize() async {
    if (_desktop) return;
    if (_initialized) return;
    await _google.initialize(
      clientId: Platform.isIOS ? _iosClientId : null,
      serverClientId: _webClientId,
    );
    _initialized = true;
  }

  Future<String> connectGoogleDrive() async {
    if (_desktop) {
      final email = await DesktopDriveAuth.instance.signIn();
      _knownDriveFileId = null;
      _lastUploadedJson = null;
      lastError = null;
      notifyListeners();
      return email;
    }
    await initialize();
    if (!_google.supportsAuthenticate()) {
      throw const FormatException('تسجيل Google غير مدعوم على هذا الجهاز');
    }
    final previousEmail = _account?.email;
    _account = await _google.authenticate(scopeHint: const [_driveScope]);
    if (previousEmail != _account!.email) {
      _knownDriveFileId = null;
      _lastUploadedJson = null;
    }
    await _accessToken(_account!, allowPrompt: true);
    lastError = null;
    notifyListeners();
    return _account!.email;
  }

  Future<void> disconnectGoogleDrive() async {
    if (_desktop) {
      await DesktopDriveAuth.instance.signOut();
      _knownDriveFileId = null;
      _lastUploadedJson = null;
      notifyListeners();
      return;
    }
    await initialize();
    await _google.signOut();
    _account = null;
    _knownDriveFileId = null;
    _lastUploadedJson = null;
    notifyListeners();
  }

  Future<GoogleSignInAccount?> _getAccount({required bool allowPrompt}) async {
    await initialize();
    if (_account != null) return _account;
    final pending = _google.attemptLightweightAuthentication();
    if (pending != null) {
      try {
        _account = await pending;
      } catch (_) {
        _account = null;
      }
    }
    if (_account == null && allowPrompt && _google.supportsAuthenticate()) {
      _account = await _google.authenticate(scopeHint: const [_driveScope]);
    }
    return _account;
  }

  Future<String?> _accessToken(
    GoogleSignInAccount account, {
    required bool allowPrompt,
  }) async {
    final authorization =
        await account.authorizationClient.authorizationForScopes(
      const [_driveScope],
    );
    if (authorization != null) return authorization.accessToken;
    if (!allowPrompt) return null;
    return (await account.authorizationClient.authorizeScopes(
      const [_driveScope],
    ))
        .accessToken;
  }

  /// توكن Drive لكل المنصات (null إذا لا يوجد تفويض وغير مسموح بنافذة)
  Future<String?> _driveToken({required bool allowPrompt}) async {
    if (_desktop) {
      return DesktopDriveAuth.instance.accessToken(allowPrompt: allowPrompt);
    }
    final account = await _getAccount(allowPrompt: allowPrompt);
    if (account == null) return null;
    return _accessToken(account, allowPrompt: allowPrompt);
  }

  void scheduleAutoBackup({
    required Future<String> Function() buildJson,
    required bool googleDriveEnabled,
    required bool iCloudEnabled,
  }) {
    _pendingUpload?.cancel();
    if (!googleDriveEnabled && !iCloudEnabled) return;
    _pendingUpload = Timer(const Duration(seconds: 3), () async {
      try {
        final json = await buildJson();
        await uploadNow(
          json: json,
          googleDriveEnabled: googleDriveEnabled,
          iCloudEnabled: iCloudEnabled,
          allowGooglePrompt: false,
        );
      } catch (_) {
        // Automatic cloud errors are shown in settings; local saving succeeds.
      }
    });
  }

  static Future<DateTime?> lastBackupAt() async {
    try {
      final sp = await SharedPreferences.getInstance();
      return DateTime.tryParse(sp.getString('lastBackupAt') ?? '');
    } catch (_) {
      return null;
    }
  }

  Future<void> uploadNow({
    required String json,
    required bool googleDriveEnabled,
    required bool iCloudEnabled,
    bool allowGooglePrompt = true,
  }) async {
    _pendingUpload?.cancel();
    if (!googleDriveEnabled && !iCloudEnabled) {
      throw const FormatException(
          'فعّل النسخ التلقائي إلى Drive أو iCloud أولاً');
    }
    uploading = true;
    lastError = null;
    notifyListeners();
    try {
      if (googleDriveEnabled) {
        await _uploadGoogleDrive(json, allowPrompt: allowGooglePrompt);
      }
      if (iCloudEnabled) await uploadICloud(json);
      _lastUploadedJson = json;
      lastSuccess = DateTime.now().toLocal().toString().substring(0, 16);
      try {
        final sp = await SharedPreferences.getInstance();
        await sp.setString('lastBackupAt', DateTime.now().toIso8601String());
      } catch (_) {}
    } catch (error) {
      lastError = _arabicError(error);
      rethrow;
    } finally {
      uploading = false;
      notifyListeners();
    }
  }

  /// يمنع جهاز قديم من استبدال نسخة Drive ببيانات أقدم: إذا كانت النسخة
  /// الموجودة رُفعت من جهاز آخر نضمّ بياناتها إلى بيانات هذا الجهاز أولاً.
  static Map<String, dynamic> Function(
      Map<String, dynamic> local, Map<String, dynamic> remote)? merger;

  Future<String> _deviceId() async {
    final sp = await SharedPreferences.getInstance();
    var id = sp.getString('backupDeviceId');
    if (id == null || id.isEmpty) {
      id = '${DateTime.now().microsecondsSinceEpoch}-${identityHashCode(this)}';
      await sp.setString('backupDeviceId', id);
    }
    return id;
  }

  Future<String> _mergeIfOtherDevice(
      String json, String fileId, String token) async {
    try {
      final deviceId = await _deviceId();
      var local = Map<String, dynamic>.from(jsonDecode(json) as Map);
      final r = await http.get(
        Uri.https('www.googleapis.com', '/drive/v3/files/$fileId',
            {'alt': 'media'}),
        headers: {'Authorization': 'Bearer $token'},
      ).timeout(const Duration(seconds: 30));
      if (r.statusCode == 200 && merger != null) {
        final remote = jsonDecode(utf8.decode(r.bodyBytes));
        if (remote is Map) {
          final rs = remote['settings'] is Map ? remote['settings'] as Map : {};
          if ('${rs['backupDeviceId'] ?? ''}' != deviceId) {
            local = merger!(local, Map<String, dynamic>.from(remote));
          }
        }
      }
      final settings = local['settings'] is Map
          ? Map<String, dynamic>.from(local['settings'] as Map)
          : <String, dynamic>{};
      settings['backupDeviceId'] = deviceId;
      local['settings'] = settings;
      return jsonEncode(local);
    } catch (_) {
      return json;
    }
  }

  static const _snapPrefix = 'wakeel-snap-';
  static const _snapKeep = 7;

  Future<void> _uploadGoogleDrive(
    String json, {
    required bool allowPrompt,
  }) async {
    final unchanged = _lastUploadedJson == json;
    await _uploadGoogleDriveMain(json, allowPrompt: allowPrompt);
    if (unchanged) return;
    try {
      await _snapshotDrive(json, allowPrompt: allowPrompt);
    } catch (_) {
      // النسخ اليومية إضافية؛ فشلها لا يمنع النسخة الأساسية.
    }
  }

  /// نسخة يومية مؤرَّخة (آخر 7 أيام) بجانب النسخة الأساسية؛ تُحدَّث كل ساعتين كحد أقصى.
  Future<void> _snapshotDrive(String json, {required bool allowPrompt}) async {
    final sp = await SharedPreferences.getInstance();
    final last = DateTime.tryParse(sp.getString('lastSnapAt') ?? '');
    final now = DateTime.now();
    if (last != null && now.difference(last) < const Duration(hours: 2)) {
      return;
    }
    final token = await _driveToken(allowPrompt: allowPrompt);
    if (token == null || token.isEmpty) return;
    final day = now.toIso8601String().substring(0, 10);
    final name = '$_snapPrefix$day.json';
    final found = await http.get(
      Uri.https('www.googleapis.com', '/drive/v3/files', {
        'q': "name = '$name' and trashed = false",
        'spaces': 'drive',
        'pageSize': '1',
        'fields': 'files(id)',
      }),
      headers: {'Authorization': 'Bearer $token'},
    ).timeout(const Duration(seconds: 30));
    if (found.statusCode < 200 || found.statusCode >= 300) return;
    final files = (jsonDecode(found.body) as Map)['files'];
    if (files is List && files.isNotEmpty) {
      final r = await http
          .patch(
            Uri.https('www.googleapis.com',
                '/upload/drive/v3/files/${files.first['id']}',
                {'uploadType': 'media'}),
            headers: {
              'Authorization': 'Bearer $token',
              'Content-Type': 'application/json; charset=UTF-8',
            },
            body: utf8.encode(json),
          )
          .timeout(const Duration(seconds: 30));
      if (r.statusCode < 200 || r.statusCode >= 300) return;
    } else {
      final boundary = 'snap_${now.microsecondsSinceEpoch}';
      final body = <int>[
        ...utf8.encode('--$boundary\r\n'),
        ...utf8.encode('Content-Type: application/json; charset=UTF-8\r\n\r\n'),
        ...utf8.encode('${jsonEncode({'name': name, 'mimeType': 'application/json'})}\r\n'),
        ...utf8.encode('--$boundary\r\n'),
        ...utf8.encode('Content-Type: application/json; charset=UTF-8\r\n\r\n'),
        ...utf8.encode('$json\r\n'),
        ...utf8.encode('--$boundary--'),
      ];
      final r = await http
          .post(
            Uri.https('www.googleapis.com', '/upload/drive/v3/files',
                {'uploadType': 'multipart'}),
            headers: {
              'Authorization': 'Bearer $token',
              'Content-Type': 'multipart/related; boundary=$boundary',
            },
            body: body,
          )
          .timeout(const Duration(seconds: 30));
      if (r.statusCode < 200 || r.statusCode >= 300) return;
    }
    await sp.setString('lastSnapAt', now.toIso8601String());
    // حذف ما زاد عن آخر 7 نسخ
    final all = await listDriveSnapshots(allowPrompt: false);
    for (final old in all.skip(_snapKeep)) {
      try {
        await http.delete(
          Uri.https('www.googleapis.com', '/drive/v3/files/${old.id}'),
          headers: {'Authorization': 'Bearer $token'},
        ).timeout(const Duration(seconds: 30));
      } catch (_) {}
    }
  }

  /// قائمة النسخ اليومية على Drive، الأحدث أولاً.
  Future<List<({String id, String name, DateTime time, int size})>>
      listDriveSnapshots({bool allowPrompt = true}) async {
    final token = await _driveToken(allowPrompt: allowPrompt);
    if (token == null || token.isEmpty) return [];
    final r = await http.get(
      Uri.https('www.googleapis.com', '/drive/v3/files', {
        'q': "name contains '$_snapPrefix' and trashed = false",
        'spaces': 'drive',
        'orderBy': 'name desc',
        'pageSize': '30',
        'fields': 'files(id,name,modifiedTime,size)',
      }),
      headers: {'Authorization': 'Bearer $token'},
    ).timeout(const Duration(seconds: 30));
    if (r.statusCode < 200 || r.statusCode >= 300) {
      throw _driveException(r.statusCode);
    }
    final files = (jsonDecode(r.body) as Map)['files'];
    if (files is! List) return [];
    return [
      for (final f in files)
        (
          id: '${f['id']}',
          name: '${f['name']}',
          time: DateTime.tryParse('${f['modifiedTime']}')?.toLocal() ??
              DateTime.now(),
          size: int.tryParse('${f['size'] ?? 0}') ?? 0,
        ),
    ];
  }

  Future<String?> downloadDriveSnapshot(String id) async {
    final token = await _driveToken(allowPrompt: true);
    if (token == null || token.isEmpty) return null;
    final r = await http.get(
      Uri.https('www.googleapis.com', '/drive/v3/files/$id', {'alt': 'media'}),
      headers: {'Authorization': 'Bearer $token'},
    ).timeout(const Duration(seconds: 30));
    if (r.statusCode < 200 || r.statusCode >= 300) {
      throw _driveException(r.statusCode);
    }
    return utf8.decode(r.bodyBytes);
  }

  Future<void> _uploadGoogleDriveMain(
    String json, {
    required bool allowPrompt,
  }) async {
    if (_lastUploadedJson == json) return;
    final token = await _driveToken(allowPrompt: allowPrompt);
    if (token == null || token.isEmpty) {
      throw const FormatException('انتهى تفويض Drive؛ أعد ربط حساب Google');
    }

    final fileId = _knownDriveFileId ?? await _findDriveBackup(token);
    if (fileId != null) {
      json = await _mergeIfOtherDevice(json, fileId, token);
    }
    if (fileId == null) {
      final boundary = 'wakeel_${DateTime.now().microsecondsSinceEpoch}';
      final metadata = jsonEncode({
        'name': _backupName,
        'mimeType': 'application/json',
      });
      final body = <int>[
        ...utf8.encode('--$boundary\r\n'),
        ...utf8.encode('Content-Type: application/json; charset=UTF-8\r\n\r\n'),
        ...utf8.encode('$metadata\r\n'),
        ...utf8.encode('--$boundary\r\n'),
        ...utf8.encode('Content-Type: application/json; charset=UTF-8\r\n\r\n'),
        ...utf8.encode('$json\r\n'),
        ...utf8.encode('--$boundary--'),
      ];
      final response = await http
          .post(
            Uri.https('www.googleapis.com', '/upload/drive/v3/files', {
              'uploadType': 'multipart',
              'fields': 'id,name,modifiedTime',
            }),
            headers: {
              'Authorization': 'Bearer $token',
              'Content-Type': 'multipart/related; boundary=$boundary',
            },
            body: body,
          )
          .timeout(const Duration(seconds: 30));
      if (response.statusCode < 200 || response.statusCode >= 300) {
        throw _driveException(response.statusCode);
      }
      _knownDriveFileId = (jsonDecode(response.body) as Map)['id']?.toString();
      return;
    }

    final response = await http
        .patch(
          Uri.https('www.googleapis.com', '/upload/drive/v3/files/$fileId', {
            'uploadType': 'media',
            'fields': 'id,name,modifiedTime',
          }),
          headers: {
            'Authorization': 'Bearer $token',
            'Content-Type': 'application/json; charset=UTF-8',
          },
          body: utf8.encode(json),
        )
        .timeout(const Duration(seconds: 30));
    if (response.statusCode < 200 || response.statusCode >= 300) {
      if (response.statusCode == 404) _knownDriveFileId = null;
      throw _driveException(response.statusCode);
    }
    _knownDriveFileId = fileId;
  }

  Future<String?> _findDriveBackup(String token) async {
    final response = await http.get(
      Uri.https('www.googleapis.com', '/drive/v3/files', {
        'q': "name = '$_backupName' and trashed = false",
        'spaces': 'drive',
        'orderBy': 'modifiedTime desc',
        'pageSize': '1',
        'fields': 'files(id,name,modifiedTime)',
      }),
      headers: {'Authorization': 'Bearer $token'},
    ).timeout(const Duration(seconds: 30));
    if (response.statusCode < 200 || response.statusCode >= 300) {
      throw _driveException(response.statusCode);
    }
    final files = (jsonDecode(response.body) as Map)['files'];
    if (files is! List || files.isEmpty) return null;
    _knownDriveFileId = '${files.first['id']}';
    return _knownDriveFileId;
  }

  Future<String?> downloadGoogleDriveBackup({bool allowPrompt = true}) async {
    final token = await _driveToken(allowPrompt: allowPrompt);
    if (token == null || token.isEmpty) return null;
    final id = _knownDriveFileId ?? await _findDriveBackup(token);
    if (id == null) return null;
    final response = await http.get(
      Uri.https('www.googleapis.com', '/drive/v3/files/$id', {
        'alt': 'media',
      }),
      headers: {'Authorization': 'Bearer $token'},
    ).timeout(const Duration(seconds: 30));
    if (response.statusCode < 200 || response.statusCode >= 300) {
      throw _driveException(response.statusCode);
    }
    return utf8.decode(response.bodyBytes);
  }

  Future<bool> isICloudAvailable() async {
    if (kIsWeb || !Platform.isIOS) return false;
    try {
      return await _icloudChannel.invokeMethod<bool>('isAvailable') ?? false;
    } on PlatformException {
      return false;
    } on MissingPluginException {
      return false;
    }
  }

  Future<void> uploadICloud(String json) async {
    if (kIsWeb || !Platform.isIOS) {
      throw const FormatException('نسخ iCloud متاح على iPhone وiPad بس');
    }
    try {
      await _icloudChannel.invokeMethod<void>('saveBackup', {'json': json});
    } on PlatformException catch (error) {
      throw FormatException(error.message ?? 'ما نجح الحفظ في iCloud Drive');
    } on MissingPluginException {
      throw const FormatException('نسخ iCloud غير مهيأ في نسخة iOS');
    }
  }

  Future<String?> downloadICloudBackup() async {
    if (kIsWeb || !Platform.isIOS) return null;
    try {
      return await _icloudChannel.invokeMethod<String>('readBackup');
    } on PlatformException catch (error) {
      throw FormatException(error.message ?? 'ما نجح قراءة نسخة iCloud');
    }
  }

  FormatException _driveException(int statusCode) {
    if (statusCode == 401 || statusCode == 403) {
      return const FormatException(
        'رفض Google الوصول إلى Drive؛ أعد ربط الحساب وتأكد من صلاحيات النسخ',
      );
    }
    return FormatException('ما نجح الاتصال بـ Google Drive (رمز $statusCode)');
  }

  String _arabicError(Object error) {
    if (error is FormatException) return error.message;
    if (error is TimeoutException)
      return 'انتهت مهلة الاتصال؛ بقيت بياناتك محفوظة محلياً';
    return 'ما نجح رفع النسخة إلى السحابة؛ بقيت بياناتك محفوظة محلياً';
  }

  @override
  void dispose() {
    _pendingUpload?.cancel();
    super.dispose();
  }
}

import 'dart:async';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:google_sign_in/google_sign_in.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:http/http.dart' as http;
import 'package:shared_preferences/shared_preferences.dart';

import '../core/app_version.dart';
import 'cloud_backup_envelope.dart';
import 'desktop_drive_auth.dart';
import 'drive_backup_store.dart';

/// Google Drive backup on Android/iOS and iCloud Documents on iOS.
/// OAuth tokens are never included in backup snapshots.
class CloudBackupService extends ChangeNotifier {
  CloudBackupService._();
  static final CloudBackupService instance = CloudBackupService._();

  static const _webClientId =
      '62463972942-b3550emqbscpbomlrhld1queiouci8cp.apps.googleusercontent.com';
  static const _iosClientId =
      '62463972942-me29ccrhmnnhhhqev8mcum0tk5p1355n.apps.googleusercontent.com';
  static const _driveScope = 'https://www.googleapis.com/auth/drive.file';
  static const _scopes = [
    _driveScope,
    'https://www.googleapis.com/auth/drive.appdata'
  ];
  static const _secure = FlutterSecureStorage();
  static const _keyName = 'milanoCloudBackupPassphrase';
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
  final _lastUploaded = <String, String>{};
  final _successful = <String, String>{};
  final _errors = <String, String>{};
  Future<void>? _statusLoad;

  String? get driveLastSuccess => _successful['drive'];
  String? get iCloudLastSuccess => _successful['icloud'];
  String? get driveError => _errors['drive'];
  String? get iCloudError => _errors['icloud'];

  Future<void> loadStatus() => _statusLoad ??= _restoreStatus();

  Future<void> _restoreStatus() async {
    try {
      final prefs = await SharedPreferences.getInstance();
      for (final provider in ['drive', 'icloud']) {
        final stamp = prefs.getString('milanoBackupAt.$provider');
        if (stamp != null) _successful[provider] = stamp;
      }
      notifyListeners();
    } catch (_) {
      // A missing preference store must not block application navigation.
    }
  }

  Future<String?> backupPassphrase() => _secure.read(key: _keyName);
  Future<void> saveBackupPassphrase(String value) async {
    if (value.length < 12) {
      throw const FormatException('عبارة التشفير تحتاج 12 حرفاً على الأقل');
    }
    await _secure.write(key: _keyName, value: value);
  }

  Future<String> decodeBackup(String json, {String? passphrase}) async =>
      CloudBackupEnvelope.open(
          json,
          passphrase ??
              (CloudBackupEnvelope.isEncrypted(json)
                  ? await backupPassphrase()
                  : null));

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
    if (uploading) throw const FormatException('انتظر اكتمال النسخ الجاري');
    if (_desktop) {
      final email = await DesktopDriveAuth.instance.signIn();
      await _clearDriveStatus();
      lastError = null;
      notifyListeners();
      return email;
    }
    await initialize();
    if (!_google.supportsAuthenticate()) {
      throw const FormatException('تسجيل Google غير مدعوم على هذا الجهاز');
    }
    final previousEmail = _account?.email;
    _account = await _google.authenticate(scopeHint: _scopes);
    if (previousEmail != _account!.email) {
      await _clearDriveStatus();
    }
    await _accessToken(_account!, allowPrompt: true);
    lastError = null;
    notifyListeners();
    return _account!.email;
  }

  Future<void> disconnectGoogleDrive() async {
    if (uploading) throw const FormatException('انتظر اكتمال النسخ الجاري');
    if (_desktop) {
      await DesktopDriveAuth.instance.signOut();
      await _clearDriveStatus();
      notifyListeners();
      return;
    }
    await initialize();
    await _google.signOut();
    _account = null;
    await _clearDriveStatus();
    notifyListeners();
  }

  Future<void> _clearDriveStatus() async {
    await loadStatus();
    _lastUploaded.remove('drive');
    _successful.remove('drive');
    _errors.remove('drive');
    final prefs = await SharedPreferences.getInstance();
    await prefs.remove('milanoBackupAt.drive');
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
      _account = await _google.authenticate(scopeHint: _scopes);
    }
    return _account;
  }

  Future<String?> _accessToken(
    GoogleSignInAccount account, {
    required bool allowPrompt,
  }) async {
    final authorization =
        await account.authorizationClient.authorizationForScopes(
      _scopes,
    );
    if (authorization != null) return authorization.accessToken;
    if (!allowPrompt) return null;
    return (await account.authorizationClient.authorizeScopes(
      _scopes,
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
    if (uploading) throw StateError('النسخ الاحتياطي قيد التنفيذ');
    if (!googleDriveEnabled && !iCloudEnabled) {
      throw const FormatException('فعّل النسخ إلى Drive أو iCloud أولاً');
    }
    _pendingUpload?.cancel();
    uploading = true;
    lastError = null;
    notifyListeners();
    try {
      await loadStatus();
      final now = DateTime.now().toUtc();
      bool due(String provider) {
        if (allowGooglePrompt) return true;
        if (_lastUploaded[provider] == json) return false;
        final previous = DateTime.tryParse(_successful[provider] ?? '');
        return previous == null ||
            now.difference(previous) >= const Duration(hours: 2);
      }

      final providers = [
        if (googleDriveEnabled && due('drive')) 'drive',
        if (iCloudEnabled && due('icloud')) 'icloud',
      ];
      if (providers.isEmpty) return;
      final passphrase = await backupPassphrase();
      if (passphrase == null) {
        for (final provider in providers) {
          _errors[provider] = 'حدّد عبارة التشفير من إعدادات النسخ';
        }
        throw const FormatException('حدّد عبارة التشفير من إعدادات النسخ');
      }
      final encrypted = await CloudBackupEnvelope.seal(json, passphrase,
          version: appVersion, now: now);
      final failures = <String>[];
      final prefs = await SharedPreferences.getInstance();
      for (final provider in providers) {
        try {
          if (provider == 'drive') {
            await _withDrive(
                allowPrompt: allowGooglePrompt,
                use: (drive) =>
                    drive.upload(encrypted, version: appVersion, now: now));
          } else {
            await uploadICloud(encrypted, now: now);
          }
          final stamp = DateTime.now().toUtc().toIso8601String();
          _successful[provider] = stamp;
          _lastUploaded[provider] = json;
          _errors.remove(provider);
          await prefs.setString('milanoBackupAt.$provider', stamp);
          await prefs.setString('lastBackupAt', stamp);
          lastSuccess = stamp;
        } catch (error) {
          final message = _arabicError(error);
          _errors[provider] = message;
          failures.add(
              '${provider == 'drive' ? 'Google Drive' : 'iCloud'}: $message');
        }
      }
      if (failures.isNotEmpty) throw FormatException(failures.join(' · '));
    } catch (error) {
      lastError = _arabicError(error);
      rethrow;
    } finally {
      uploading = false;
      notifyListeners();
    }
  }

  Future<T> _withDrive<T>({
    required bool allowPrompt,
    required Future<T> Function(DriveBackupStore) use,
  }) async {
    final token = await _driveToken(allowPrompt: allowPrompt);
    if (token == null || token.isEmpty) {
      throw const FormatException('انتهى تفويض Drive؛ أعد ربط حساب Google');
    }
    final client = http.Client();
    try {
      return await use(DriveBackupStore(client, token));
    } finally {
      client.close();
    }
  }

  Future<List<DriveSnapshot>> listDriveSnapshots({bool allowPrompt = true}) =>
      _withDrive(allowPrompt: allowPrompt, use: (drive) => drive.snapshots());

  Future<String?> downloadDriveSnapshot(String id) =>
      _withDrive(allowPrompt: true, use: (drive) => drive.download(id));

  Future<Uri> driveFolderUri() => _withDrive(
      allowPrompt: true,
      use: (drive) async {
        final id = await drive.folder(create: true);
        return Uri.https('drive.google.com', '/drive/folders/$id');
      });

  Future<String?> downloadGoogleDriveBackup({bool allowPrompt = true}) =>
      _withDrive(
          allowPrompt: allowPrompt,
          use: (drive) async {
            final id = (await drive.snapshots()).firstOrNull?.id;
            return id == null ? null : drive.download(id);
          });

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

  Future<void> uploadICloud(String json, {required DateTime now}) async {
    if (kIsWeb || !Platform.isIOS) {
      throw const FormatException('نسخ iCloud متاح على iPhone وiPad بس');
    }
    try {
      await _icloudChannel.invokeMethod<void>('saveBackup', {
        'json': json,
        'name':
            'milano-backup-${now.toUtc().toIso8601String().replaceAll(':', '-')}-v$appVersion',
      });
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

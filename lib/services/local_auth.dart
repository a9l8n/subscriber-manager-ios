import 'package:flutter/foundation.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:local_auth/local_auth.dart';

class LocalAuthService extends ChangeNotifier {
  LocalAuthService._();
  static final LocalAuthService instance = LocalAuthService._();

  static const _userKey = 'local_app_username';
  static const _passwordKey = 'local_app_password';
  final FlutterSecureStorage _storage = const FlutterSecureStorage();

  bool initialized = false;
  bool hasAccount = false;
  bool authenticated = false;
  String? username;
  String? savedPassword;

  Future<void> initialize() async {
    username = await _storage.read(key: _userKey);
    savedPassword = await _storage.read(key: _passwordKey);
    hasAccount = username != null && savedPassword != null;
    initialized = true;
    authenticated = false;
    notifyListeners();
  }

  Future<void> createAccount(String user, String password) async {
    final normalized = user.trim();
    await _storage.write(key: _userKey, value: normalized);
    await _storage.write(key: _passwordKey, value: password);
    username = normalized;
    savedPassword = password;
    hasAccount = true;
    authenticated = true;
    notifyListeners();
  }

  Future<bool> signIn(String user, String password) async {
    final savedUser = await _storage.read(key: _userKey);
    final storedPassword = await _storage.read(key: _passwordKey);
    if (savedUser == null ||
        storedPassword == null ||
        savedUser.toLowerCase() != user.trim().toLowerCase() ||
        storedPassword != password) {
      return false;
    }
    username = savedUser;
    savedPassword = storedPassword;
    hasAccount = true;
    authenticated = true;
    notifyListeners();
    return true;
  }

  Future<bool> verifyLocalPassword(String input) async {
    final saved = await _storage.read(key: _passwordKey);
    return authenticated && saved != null && saved.isNotEmpty && saved == input;
  }

  final LocalAuthentication _bio = LocalAuthentication();

  /// هل الجهاز يدعم بصمة الوجه/الإصبع أو رمز القفل
  Future<bool> biometricAvailable() async {
    try {
      return await _bio.isDeviceSupported();
    } catch (_) {
      return false;
    }
  }

  /// يطلب بصمة الوجه (ويرجع لرمز قفل الجوال إن فشلت)
  Future<bool> verifyBiometric() async {
    try {
      return await _bio.authenticate(
        localizedReason: 'افتح إدارة المشتركين',
        options: const AuthenticationOptions(
          stickyAuth: true,
          biometricOnly: false,
        ),
      );
    } catch (_) {
      return false;
    }
  }

  /// تأكيد بصمة الوجه لعملية حساسة (مثل استخدام بطاقة محفوظة)
  Future<bool> confirmSensitive(String reason) async {
    try {
      if (!await _bio.isDeviceSupported()) return true;
      return await _bio.authenticate(
        localizedReason: reason,
        options: const AuthenticationOptions(
            stickyAuth: true, biometricOnly: false),
      );
    } catch (_) {
      return false;
    }
  }

  /// دخول بالبصمة: يعتمد على الحساب المحفوظ على الجهاز
  Future<bool> signInWithBiometric() async {
    if (!hasAccount) return false;
    if (!await verifyBiometric()) return false;
    authenticated = true;
    notifyListeners();
    return true;
  }

  /// قفل التطبيق (يرجع لشاشة الدخول)
  void lock() {
    if (!authenticated) return;
    authenticated = false;
    notifyListeners();
  }

  Future<void> signOut() async {
    authenticated = false;
    notifyListeners();
  }

  Future<void> deleteLocalAccount() async {
    await _storage.delete(key: _userKey);
    await _storage.delete(key: _passwordKey);
    username = null;
    savedPassword = null;
    hasAccount = false;
    authenticated = false;
    notifyListeners();
  }
}

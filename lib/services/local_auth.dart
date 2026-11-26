import 'package:flutter/foundation.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';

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

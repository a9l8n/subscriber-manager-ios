import 'package:flutter_secure_storage/flutter_secure_storage.dart';

/// بطاقة محفوظة محلياً في Keychain/Keystore لتعبئة صفحة تبادل.
/// لا يُحفظ رمز CVV أبداً؛ يدخله المستخدم بنفسه في كل عملية.
class SavedCard {
  final String number;
  final String month; // MM
  final String year; // YY
  final String name;
  const SavedCard(this.number, this.month, this.year, this.name);

  String get last4 =>
      number.length >= 4 ? number.substring(number.length - 4) : number;
}

class CardVault {
  static const _s = FlutterSecureStorage();
  static const _kNum = 'card_number';
  static const _kExp = 'card_exp';
  static const _kName = 'card_name';

  static Future<SavedCard?> load() async {
    try {
      final n = await _s.read(key: _kNum);
      final e = await _s.read(key: _kExp);
      if (n == null || n.isEmpty || e == null || e.length != 4) return null;
      return SavedCard(
          n, e.substring(0, 2), e.substring(2), await _s.read(key: _kName) ?? '');
    } catch (_) {
      return null;
    }
  }

  static Future<void> save(SavedCard c) async {
    await _s.write(key: _kNum, value: c.number);
    await _s.write(key: _kExp, value: '${c.month}${c.year}');
    await _s.write(key: _kName, value: c.name);
  }

  static Future<void> clear() async {
    await _s.delete(key: _kNum);
    await _s.delete(key: _kExp);
    await _s.delete(key: _kName);
  }
}

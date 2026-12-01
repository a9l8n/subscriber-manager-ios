import 'dart:convert';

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

  /// معرّف ثابت للبطاقة (آخر 4 + الانتهاء) دون كشف الرقم
  String get id => '$last4$month$year';

  Map<String, dynamic> toJson() =>
      {'n': number, 'm': month, 'y': year, 'h': name};
  static SavedCard? fromJson(dynamic j) {
    if (j is! Map) return null;
    final n = '${j['n'] ?? ''}';
    final m = '${j['m'] ?? ''}';
    final y = '${j['y'] ?? ''}';
    if (n.length < 13 || m.length != 2 || y.length != 2) return null;
    return SavedCard(n, m, y, '${j['h'] ?? ''}');
  }
}

class CardVault {
  // Keychain: «هذا الجهاز فقط» → لا يدخل نسخ iCloud/iTunes ولا ينتقل لجهاز آخر، ولا مزامنة iCloud Keychain.
  // أندرويد: التخزين الافتراضي المشفّر بالـKeystore، ومستبعد من النسخ الاحتياطي عبر res/xml/backup_rules.xml.
  static const _s = FlutterSecureStorage(
    iOptions: IOSOptions(
      accessibility: KeychainAccessibility.unlocked_this_device,
      synchronizable: false,
    ),
  );
  // المفاتيح القديمة (بطاقة واحدة) — تُقرأ للترحيل فقط ولا تُحذف إلا عند clear()
  static const _kNum = 'card_number';
  static const _kExp = 'card_exp';
  static const _kName = 'card_name';
  static const _kList = 'cards_v2';
  static const _kDefault = 'cards_v2_default';

  static Future<SavedCard?> _legacy() async {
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

  /// كل البطاقات المحفوظة (مع ترحيل تلقائي للبطاقة القديمة)
  static Future<List<SavedCard>> all() async {
    try {
      final raw = await _s.read(key: _kList);
      if (raw != null && raw.isNotEmpty) {
        final l = (jsonDecode(raw) as List)
            .map(SavedCard.fromJson)
            .whereType<SavedCard>()
            .toList();
        return l;
      }
    } catch (_) {}
    final old = await _legacy();
    if (old != null) {
      await _write([old]);
      await _s.write(key: _kDefault, value: old.id);
      return [old];
    }
    return [];
  }

  static Future<void> _write(List<SavedCard> l) =>
      _s.write(key: _kList, value: jsonEncode(l.map((e) => e.toJson()).toList()));

  static Future<String?> defaultId() async {
    try {
      return await _s.read(key: _kDefault);
    } catch (_) {
      return null;
    }
  }

  static Future<void> setDefault(String id) =>
      _s.write(key: _kDefault, value: id);

  /// البطاقة الافتراضية (أو أول بطاقة)
  static Future<SavedCard?> load() async {
    final l = await all();
    if (l.isEmpty) return null;
    final d = await defaultId();
    return l.firstWhere((c) => c.id == d, orElse: () => l.first);
  }

  /// يحفظ/يحدّث بطاقة؛ تصبح الافتراضية إن لم تكن هناك افتراضية
  static Future<void> save(SavedCard c, {bool makeDefault = true}) async {
    final l = await all();
    l.removeWhere((e) => e.id == c.id);
    l.add(c);
    await _write(l);
    if (makeDefault || await defaultId() == null) await setDefault(c.id);
  }

  static Future<void> remove(String id) async {
    final l = await all();
    l.removeWhere((e) => e.id == id);
    await _write(l);
    if (await defaultId() == id) {
      if (l.isEmpty) {
        await _s.delete(key: _kDefault);
      } else {
        await setDefault(l.first.id);
      }
    }
  }

  static Future<void> clear() async {
    await _s.delete(key: _kList);
    await _s.delete(key: _kDefault);
    await _s.delete(key: _kNum);
    await _s.delete(key: _kExp);
    await _s.delete(key: _kName);
  }
}

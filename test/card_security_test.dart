// حراسة أمان بيانات البطاقة (فحص ثابت للكود): لا CVV مخزّن، ولا بطاقة في النسخ الاحتياطية أو السجلات.
//   flutter test test/card_security_test.dart
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';

List<File> _dart() => Directory('lib')
    .listSync(recursive: true)
    .whereType<File>()
    .where((f) => f.path.endsWith('.dart'))
    .toList();

void main() {
  test('لا يوجد أي حفظ لـ CVV/CVC', () {
    final bad = RegExp(r'''write\(\s*key:\s*['"][^'"]*(cvv|cvc|cv2|security_?code)''',
        caseSensitive: false);
    for (final f in _dart()) {
      expect(bad.hasMatch(f.readAsStringSync()), isFalse, reason: f.path);
    }
    final vault = File('lib/services/card_vault.dart').readAsStringSync();
    expect(RegExp(r'cvv|cvc', caseSensitive: false).hasMatch(vault.replaceAll(RegExp(r'//.*'), '')), isFalse);
  });

  test('البطاقة بمخزن Keychain «هذا الجهاز فقط» وبلا مزامنة', () {
    final vault = File('lib/services/card_vault.dart').readAsStringSync();
    expect(vault, contains('unlocked_this_device'));
    expect(vault, contains('synchronizable: false'));
  });

  test('CardVault لا يُستعمل بالنسخ الاحتياطي ولا بحالة التطبيق', () {
    for (final f in _dart()) {
      final n = f.path.replaceAll('\\', '/');
      if (n.endsWith('card_vault.dart') || n.endsWith('tabadul_payment_screen.dart')) continue;
      final src = f.readAsStringSync();
      expect(src.contains('CardVault') || src.contains('SavedCard'), isFalse,
          reason: 'CardVault مستعمل خارج شاشة الدفع: $n');
    }
  });

  test('لا طباعة لرقم البطاقة بالسجلات', () {
    final src = File('lib/screens/tabadul_payment_screen.dart').readAsStringSync();
    expect(RegExp(r'(print|debugPrint|log)\s*\([^)]*(number|_card|card\.)').hasMatch(src), isFalse);
  });

  test('أندرويد: التخزين الآمن مستبعد من النسخ الاحتياطي', () {
    final m = File('android/app/src/main/AndroidManifest.xml').readAsStringSync();
    expect(m, contains('fullBackupContent'));
    expect(m, contains('dataExtractionRules'));
    expect(File('android/app/src/main/res/xml/backup_rules.xml').readAsStringSync(),
        contains('FlutterSecureStorage.xml'));
  });
}

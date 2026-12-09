import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:wakeel_app/core/i18n.dart';

/// كل نص يمرّ عبر Tr.t في الكود يجب أن تكون له ترجمة إنجليزية؛ يمنع إضافة
/// نص عربي جديد بلا مقابل.
void main() {
  test('كل Tr.t له ترجمة إنجليزية', () {
    // Tr.t('نص') وTr.p('قالب {0}', [..]): كلاهما يحتاج مقابلاً إنجليزياً.
    final re = RegExp(r"Tr\.[tp]\('((?:[^'\\]|\\.)*)'[,)]");
    final missing = <String>{};
    for (final f in Directory('lib')
        .listSync(recursive: true)
        .whereType<File>()
        .where((f) => f.path.endsWith('.dart'))) {
      for (final m in re.allMatches(f.readAsStringSync())) {
        final key = m.group(1)!.replaceAll(r"\'", "'").replaceAll(r'\n', '\n').replaceAllMapped(
            RegExp(r'\\u([0-9a-fA-F]{4})'), (u) => String.fromCharCode(int.parse(u.group(1)!, radix: 16)));
        if (!Tr.hasEnglish(key)) missing.add('${f.path}: $key');
      }
    }
    expect(missing, isEmpty, reason: missing.join('\n'));
  });
}

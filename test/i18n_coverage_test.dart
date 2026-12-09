import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:wakeel_app/core/i18n.dart';

/// كل نص يمرّ عبر Tr.t في الكود يجب أن تكون له ترجمة إنجليزية؛ يمنع إضافة
/// نص عربي جديد بلا مقابل.
void main() {
  test('كل Tr.t له ترجمة إنجليزية', () {
    final re = RegExp(r"Tr\.t\('((?:[^'\\]|\\.)*)'\)");
    final missing = <String>{};
    for (final f in Directory('lib')
        .listSync(recursive: true)
        .whereType<File>()
        .where((f) => f.path.endsWith('.dart'))) {
      for (final m in re.allMatches(f.readAsStringSync())) {
        final key = m.group(1)!.replaceAll(r"\'", "'");
        if (!Tr.hasEnglish(key)) missing.add('${f.path}: $key');
      }
    }
    expect(missing, isEmpty, reason: missing.join('\n'));
  });
}

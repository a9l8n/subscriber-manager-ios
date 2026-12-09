// R08: قتل حقيقي للعملية **أثناء الاسترداد نفسه** (لا انقطاع محقون)، ثم استرداد
// ثانٍ في عملية أخرى: الأصل لا يضيع والقفل يتحرر.
//
// خارج مجلد test عمداً: يشغّل `flutter test` فرعياً، وهذا يفشل إن كانت عملية
// اختبار أخرى تمسك مكتبة SQLCipher. البوابة تشغّله وحده كمرحلة حرجة.
library;

import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:wakeel_app/data/backup/restore_service.dart';

const _original = 'ORIGINAL-DATABASE';

void main() {
  late Directory dir;
  late String sep;

  setUp(() async {
    dir = await Directory.systemTemp.createTemp('milano_kill_');
    sep = Platform.pathSeparator;
  });
  tearDown(() async {
    try {
      await dir.delete(recursive: true);
    } catch (_) {}
  });

  File file(String name) => File('${dir.path}$sep$name');

  for (final (name, targetText, step, outcome) in [
    ('إعادة الأصل المزاح', null, 'recover-restored', 'rolled-back'),
    ('إزاحة الهدف المخالف', 'PARTIAL', 'recover-moved-aside', 'rolled-back'),
    ('إعادة الأصل بعد المخالف', 'PARTIAL', 'recover-restored', 'needs-manual'),
  ]) {
    test('قتل بعد $name: الأصل لا يضيع', () async {
      await file('target.before').writeAsString(_original);
      if (targetText != null) {
        await file('target.db').writeAsString(targetText);
      } else {
        await file('staging.db').writeAsString('NEW');
      }
      await file('target.db.restore-journal.json').writeAsString(jsonEncode({
        'phase': 'prepared',
        'target': file('target.db').path,
        'staging': file('staging.db').path,
        'stagingSha256': '0' * 64,
        'before': file('target.before').path,
        'hadTarget': true,
        'backupId': 'kill',
        'at': 'kill',
      }));

      final child = await Process.run(
        'flutter',
        ['test', '--no-pub', 'tool/recovery_kill_child_test.dart'],
        runInShell: true,
        environment: {'MILANO_CRASH_DIR': dir.path, 'MILANO_CRASH_STEP': step},
      );

      expect(file('reached').existsSync(), isTrue,
          reason: '${child.stdout}\n${child.stderr}');
      expect(child.exitCode, isNot(0));
      expect(int.parse(file('reached').readAsStringSync()), isNot(pid));

      final service = RestoreService(
        targetPath: file('target.db').path,
        stagingPath: file('staging.db').path,
        currentAgentId: 'agent',
      );
      expect(await service.recover(), outcome);
      expect(await file('target.db').readAsString(), _original);
      await service.recover();
      expect(await file('target.db').readAsString(), _original);
    }, timeout: const Timeout(Duration(minutes: 5)));
  }
}

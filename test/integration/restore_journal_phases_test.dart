// R08: كل حالة ملفات يمكن أن يتركها انقطاع أثناء التبديل أو أثناء الاسترداد
// نفسه (انهياران متتاليان). ملفات وهمية: الاسترداد يتعامل مع الأسماء والبصمات.
@Tags(['integration'])
library;

import 'dart:convert';
import 'dart:io';

import 'package:cryptography/cryptography.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:wakeel_app/data/backup/restore_service.dart';

const _old = 'ORIGINAL-DATABASE';
const _new = 'RESTORED-DATABASE';

Future<String> _sha(String text) async =>
    (await Sha256().hash(utf8.encode(text)))
        .bytes
        .map((b) => b.toRadixString(16).padLeft(2, '0'))
        .join();

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late Directory dir;
  late File target, staging, before, journal;

  setUp(() async {
    dir = await Directory.systemTemp.createTemp('milano_journal_');
    String path(String name) => '${dir.path}${Platform.pathSeparator}$name';
    target = File(path('db'));
    staging = File(path('db.staging'));
    before = File(path('db.before'));
    journal = File('${target.path}.restore-journal.json');
  });

  tearDown(() async {
    try {
      await dir.delete(recursive: true);
    } catch (_) {}
  });

  Future<void> arrange({
    String? targetText,
    String? stagingText,
    String? beforeText,
    String phase = 'prepared',
    bool? hadTarget,
  }) async {
    if (targetText != null) await target.writeAsString(targetText);
    if (stagingText != null) await staging.writeAsString(stagingText);
    if (beforeText != null) await before.writeAsString(beforeText);
    await journal.writeAsString(jsonEncode({
      'phase': phase,
      'target': target.path,
      'staging': staging.path,
      'stagingSha256': await _sha(_new),
      'before': before.path,
      'backupId': 'b',
      'at': 'now',
      if (hadTarget != null) 'hadTarget': hadTarget,
    }));
  }

  Future<String> recover({String? dieAt}) => RestoreService(
          targetPath: target.path,
          stagingPath: staging.path,
          currentAgentId: 'agent',
          onPhase: (phase) async {
            if (phase == dieAt) throw StateError('انقطاع');
          }).recover();

  Future<String?> read(File file) async =>
      await file.exists() ? file.readAsString() : null;

  /// النصوص الباقية على القرص بأي اسم: لا يُفقد محتوى.
  Future<List<String>> contents() async => [
        for (final entry in dir.listSync().whereType<File>())
          if (!entry.path.contains('.restore-journal'))
            await entry.readAsString()
      ];

  test('قبل أي تبديل: يبقى الأصل', () async {
    await arrange(targetText: _old, stagingText: _new, hadTarget: true);
    expect(await recover(), 'rolled-back');
    expect(await read(target), _old);
    expect(await recover(), 'already-rolled-back');
  });

  test('بعد إزاحة الأصل: يُعاد، ثم انقطاع قبل كتابة السجل', () async {
    await arrange(stagingText: _new, beforeText: _old, hadTarget: true);
    expect(await recover(), 'rolled-back');
    expect(await read(target), _old);
    // الانهيار الثاني: الأصل عاد والسجل ما زال prepared.
    await arrange(phase: 'prepared', hadTarget: true);
    expect(await recover(), 'rolled-back');
    expect(await read(target), _old);
  });

  test('بعد التبديل وقبل كتابة done: يُثبَّت الجديد', () async {
    await arrange(targetText: _new, beforeText: _old, hadTarget: true);
    expect(await recover(), 'completed-forward');
    expect(await read(target), _new);
    expect(await recover(), 'already-done');
  });

  test('هدف لا يطابق النسخة ومعه الأصل: يُعاد الأصل ولا يُحذف الآخر', () async {
    await arrange(targetText: 'PARTIAL', beforeText: _old, hadTarget: true);
    expect(await recover(), 'rolled-back-after-mismatch');
    expect(await read(target), _old);
    expect(await contents(), containsAll([_old, 'PARTIAL']));
  });

  test('انهياران: أُعيد الأصل ثم انقطع قبل تسجيله، فلا يُزاح من مكانه', () async {
    // الحالة بعد انقطاع استرداد «عدم المطابقة»: الهدف هو الأصل، ولا before.
    await arrange(targetText: _old, hadTarget: true);
    expect(await recover(), 'needs-manual');
    expect(await read(target), _old);
    expect(await recover(), 'needs-manual');
    expect(await read(target), _old);
  });

  test('أول استعادة على حاسبة بلا قاعدة انقطعت قبل التبديل: لا قفل دائم',
      () async {
    await arrange(stagingText: _new, hadTarget: false);
    expect(await recover(), 'rolled-back');
    expect(await target.exists(), isFalse);
    expect(await recover(), 'already-rolled-back');
  });

  test('أصل كان موجوداً واختفى هو والمزاح: يبقى للمراجعة اليدوية', () async {
    await arrange(stagingText: _new, hadTarget: true);
    expect(await recover(), 'needs-manual');
    // سجل قديم بلا الحقل يعامَل بالحذر نفسه.
    await arrange(stagingText: _new);
    expect(await recover(), 'needs-manual');
  });

  // انقطاع الاسترداد الحقيقي نفسه عند كل خطوة يلمس بها الملفات، ثم استرداد ثانٍ.
  for (final (name, arrangeState, step, outcome) in [
    ('إعادة الأصل المزاح', (targetText: null, stagingText: _new),
        'recover-restored', 'rolled-back'),
    ('إزاحة الهدف المخالف', (targetText: 'PARTIAL', stagingText: null),
        'recover-moved-aside', 'rolled-back'),
    ('إعادة الأصل بعد المخالف', (targetText: 'PARTIAL', stagingText: null),
        'recover-restored', 'needs-manual'),
  ]) {
    test('انقطاع الاسترداد بعد $name: الأصل لا يضيع', () async {
      await arrange(
          targetText: arrangeState.targetText,
          stagingText: arrangeState.stagingText,
          beforeText: _old,
          hadTarget: true);
      await expectLater(recover(dieAt: step), throwsStateError);
      expect(await contents(), contains(_old));

      expect(await recover(), outcome);
      expect(await read(target), _old);
      await recover();
      expect(await read(target), _old);
    });
  }

  test('سجل مبتور يوقف الفتح ولا يلمس الملفات', () async {
    await target.writeAsString(_old);
    await journal.writeAsString('{"phase":"prep');
    expect(await recover(), 'journal-corrupt');
    expect(await read(target), _old);
  });
}

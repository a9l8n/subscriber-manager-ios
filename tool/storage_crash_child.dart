// عملية فرعية حقيقية لاختبارات الانهيار في R07: تُجهّز حالة الملفات التي
// يتركها انقطاع حقيقي (نسخ/تحقق/مرشّح/تنظيف/استرداد)، ثم تُنهي نفسها قسرياً
// (TerminateProcess على Windows) بلا finally ولا إغلاق طبيعي.
//
// الاسترداد نفسه لا يُنفَّذ هنا: العملية الأم (المُعاد تشغيلها) تشغّله بالكود
// الحقيقي وتتحقق من عدم فقدان البيانات أو تكرار العمليات. البصمة تُحسب في
// العملية الأم وتُمرَّر جاهزة، فيبقى الطفل على dart:io فقط.
import 'dart:convert';
import 'dart:io';

Never _die(String dir, String mode) {
  File('$dir${Platform.pathSeparator}reached-$mode')
      .writeAsStringSync('$pid', flush: true);
  Process.killPid(pid);
  exit(99);
}

Future<void> main(List<String> args) async {
  final mode = args[0];
  final dir = args[1];
  final stagingSha = args.length > 2 ? args[2] : '';
  final sep = Platform.pathSeparator;
  final target = '$dir${sep}target.db';
  final staging = '$dir${sep}staging.db';

  Future<void> write(String path, String content) async {
    await File(path).parent.create(recursive: true);
    await File(path).writeAsString(content, flush: true);
  }

  switch (mode) {
    case 'backup-temp':
      final temp = Directory('$dir${sep}backup-temp')..createSync();
      final files = [
        '${temp.path}${sep}portable-0123456789abcdef.db',
        '${temp.path}${sep}portable-0123456789abcdef.db-wal',
        '${temp.path}${sep}portable-0123456789abcdef.db-shm',
      ];
      for (final file in files) {
        await write(file, 'ENCRYPTED-PORTABLE-PAYLOAD');
      }
      await write(
        '$dir${sep}source.db.staging-cleanup.json',
        jsonEncode({
          'version': 1,
          'entries': [
            for (final file in files)
              {
                'path': file,
                'kind': 'backup-temp',
                'root': temp.path,
                'recordedAt': 'harness',
              },
          ],
        }),
      );
      _die(dir, mode);

    case 'verify-staging':
      for (final file in [
        staging,
        '$staging-wal',
        '$staging-shm',
        '$staging.stale-old',
      ]) {
        await write(file, 'ENCRYPTED-STAGING');
      }
      _die(dir, mode);

    case 'candidate':
      final candidate = '$target.restore-candidate-2026.db';
      for (final file in [candidate, '$candidate-wal', '$candidate-shm']) {
        await write(file, 'CANDIDATE');
      }
      _die(dir, mode);

    case 'cleanup-recovery':
      final files = [staging, '$staging-wal', '$staging.stale-1'];
      for (final file in files) {
        await write(file, 'STAGING-FAMILY');
      }
      await write(
        '$target.staging-cleanup.json',
        jsonEncode({
          'version': 1,
          'entries': [
            for (final file in files)
              {
                'path': file,
                'kind': 'restore-staging',
                'root': staging,
                'recordedAt': 'harness',
              },
          ],
        }),
      );
      // انقطاع داخل الاسترداد نفسه: حُذف أول ملف ولم يُحدَّث السجل بعد.
      await File(files.first).delete();
      _die(dir, mode);

    case 'recovery-crash':
      final before = '$target.before-restore-harness';
      await File(target).rename(before);
      await write(staging, 'STAGING');
      await write(
        '$target.restore-journal.json',
        jsonEncode({
          'phase': 'prepared',
          'target': target,
          'staging': staging,
          'stagingSha256': stagingSha,
          'before': before,
          'backupId': 'harness',
          'at': 'harness',
        }),
      );
      // خطوة استرداد حقيقية ثم انقطاع قبل تثبيت phase.
      await File(before).rename(target);
      _die(dir, mode);

    case 'commit-done':
      final before = '$target.before-restore-harness';
      await write(target, 'NEW-DATABASE');
      await write(before, 'OLD-DATABASE');
      await write(
        '$target.restore-journal.json',
        jsonEncode({
          'phase': 'done',
          'target': target,
          'staging': staging,
          'stagingSha256': stagingSha,
          'before': before,
          'backupId': 'harness',
          'at': 'harness',
        }),
      );
      _die(dir, mode);

    default:
      stderr.writeln('unknown mode: $mode');
      exit(2);
  }
}

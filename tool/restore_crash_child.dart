// عملية فرعية حقيقية لاختبار الانهيار: تنفّذ مراحل journal/rename للاستعادة ثم
// تُنهي نفسها قسرياً (TerminateProcess على Windows) بلا تنفيذ finally.
// عمليات ملفات فقط (dart:io)، فتعمل بعملية Dart مستقلة بلا محرك Flutter.
import 'dart:convert';
import 'dart:io';

Never _die(String dir, String phase) {
  File('$dir${Platform.pathSeparator}reached-$phase')
      .writeAsStringSync('$pid', flush: true);
  Process.killPid(pid); // TerminateProcess: لا finally ولا إغلاق طبيعي
  exit(99); // لا يُتوقع الوصول
}

Future<void> main(List<String> args) async {
  final dir = args[0];
  final phase = args[1];
  final stagingSha = args[2];
  final sep = Platform.pathSeparator;
  final target = '$dir${sep}target.db';
  final staging = '$dir${sep}staging.db';
  final before = '$dir${sep}target.before-restore-harness';
  final journal = '$target.restore-journal.json';

  await File(journal).writeAsString(
    jsonEncode({
      'phase': 'prepared',
      'target': target,
      'staging': staging,
      'stagingSha256': stagingSha,
      'before': before,
      'backupId': 'harness',
      'at': 'harness',
    }),
    flush: true,
  );
  if (phase == 'journal-prepared') _die(dir, phase);

  await File(target).rename(before);
  if (phase == 'moved-before') _die(dir, phase);

  await File(staging).rename(target);
  if (phase == 'moved-staging') _die(dir, phase);
  exit(0);
}

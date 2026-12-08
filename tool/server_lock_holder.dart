// عملية مستقلة تحمل قفل السيرفر المركزي حتى يصل سطر على stdin.
// للاختبارات فقط: يثبت أن منع تشغيل سيرفرين يعمل بين عمليات منفصلة.
import 'dart:io';

Future<void> main(List<String> args) async {
  final path = args.first;
  final file = await File(path).open(mode: FileMode.write);
  await file.lock(FileLock.blockingExclusive);
  stdout.writeln('locked');
  await stdin.first;
  await file.unlock();
  await file.close();
  stdout.writeln('released');
  exit(0);
}

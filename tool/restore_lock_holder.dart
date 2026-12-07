// عملية مستقلة تحمل قفل قاعدة (مشترك أو حصري) حتى يصل سطر على stdin.
// للاختبارات فقط: يثبت أن التنسيق يعمل بين عمليات منفصلة لا عزل فقط.
import 'dart:io';

import 'package:wakeel_app/data/db/restore_coordinator.dart';

Future<void> main(List<String> args) async {
  final path = args.first;
  final mode = args.length > 1 ? args[1] : 'shared';
  if (mode == 'exclusive') {
    final lock = await RestoreCoordinator.acquireExclusive(path,
        timeout: const Duration(seconds: 20));
    stdout.writeln('locked');
    await stdin.first;
    await lock.release();
  } else {
    await RestoreCoordinator.acquireShared(path,
        timeout: const Duration(seconds: 20));
    stdout.writeln('locked');
    await stdin.first;
    await RestoreCoordinator.releaseShared(path);
  }
  stdout.writeln('released');
  exit(0);
}

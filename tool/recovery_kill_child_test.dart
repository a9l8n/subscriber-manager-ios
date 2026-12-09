// عملية فرعية يشغّلها `tool/recovery_kill_test.dart`: تنفّذ `RestoreService.recover()`
// الحقيقي وتُنهي نفسها قسرياً (TerminateProcess) عند الخطوة المطلوبة.
// ليست ضمن مجلد test: لا معنى لتشغيلها وحدها.
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:wakeel_app/data/backup/restore_service.dart';

void main() {
  test('استرداد يُقتل عند خطوة', () async {
    final dir = Platform.environment['MILANO_CRASH_DIR']!;
    final step = Platform.environment['MILANO_CRASH_STEP']!;
    final sep = Platform.pathSeparator;
    await RestoreService(
      targetPath: '$dir${sep}target.db',
      stagingPath: '$dir${sep}staging.db',
      currentAgentId: 'agent',
      onPhase: (phase) async {
        if (phase != step) return;
        File('$dir${sep}reached').writeAsStringSync('$pid', flush: true);
        Process.killPid(pid);
        await Future<void>.delayed(const Duration(minutes: 1));
      },
    ).recover();
    fail('لم تُقتل العملية عند $step');
  });
}

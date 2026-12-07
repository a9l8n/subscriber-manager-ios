// R06: تنسيق الاستعادة عبر العزل بأقفال ملفات نظامية (لا mutex محلي).
@Tags(['integration'])
library;

import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:isolate';

import 'package:flutter_test/flutter_test.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';
import 'package:wakeel_app/data/db/database.dart';
import 'package:wakeel_app/data/db/database_scheduler.dart';
import 'package:wakeel_app/data/db/restore_coordinator.dart';

import '../support/relational_env.dart';

/// يفتح اتصالاً (قفل مشترك) ويبقيه حتى 'release'.
Future<void> _holdShared(List<Object?> args) async {
  final path = args[0] as String;
  final out = args[1] as SendPort;
  final inbox = ReceivePort();
  out.send(inbox.sendPort);
  sqfliteFfiInit();
  databaseFactory = databaseFactoryFfi;
  final db = await WakeelDatabase.open(path: path);
  out.send('opened');
  await for (final message in inbox) {
    if (message == 'release') break;
  }
  await db.close();
  out.send('closed');
  inbox.close();
}

class _Messages {
  _Messages(ReceivePort port) {
    _subscription = port.listen((message) {
      if (_waiters.isNotEmpty) {
        _waiters.removeAt(0).complete(message);
      } else {
        _queue.add(message);
      }
    });
  }

  final List<dynamic> _queue = [];
  final List<Completer<dynamic>> _waiters = [];
  late final StreamSubscription<dynamic> _subscription;

  Future<dynamic> next({Duration? timeout}) {
    if (_queue.isNotEmpty) return Future.value(_queue.removeAt(0));
    final waiter = Completer<dynamic>();
    _waiters.add(waiter);
    if (timeout == null) return waiter.future;
    return waiter.future.timeout(timeout, onTimeout: () {
      _waiters.remove(waiter);
      return 'timeout';
    });
  }

  Future<void> close() => _subscription.cancel();
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  late RelationalEnv env;
  setUp(() async {
    env = RelationalEnv();
    await env.setUp();
  });
  tearDown(() => env.tearDown());

  String newPath() => '${env.dir.path}${Platform.pathSeparator}coord.db';

  test('اتصال في عزل آخر يمنع الاستعادة الحصرية (fail-closed)', () async {
    final path = newPath();
    final port = ReceivePort();
    addTearDown(port.close);
    final messages = _Messages(port);
    final isolate = await Isolate.spawn(_holdShared, [path, port.sendPort]);
    addTearDown(isolate.kill);

    final inbox = await messages.next() as SendPort;
    expect(await messages.next(), 'opened');

    var ran = false;
    await expectLater(
      DatabaseScheduler.exclusive(
        path,
        () async {
          ran = true;
        },
        lockTimeout: const Duration(milliseconds: 500),
      ),
      throwsA(isA<RestoreLockTimeout>()),
    );
    expect(ran, isFalse, reason: 'نُفّذت الاستعادة بلا ملكية حصرية');

    inbox.send('release');
    expect(await messages.next(), 'closed');

    await DatabaseScheduler.exclusive(
      path,
      () async {
        ran = true;
      },
      lockTimeout: const Duration(seconds: 3),
    );
    expect(ran, isTrue);
  });

  test('القفل الحصري يمنع فتح اتصالات جديدة حتى يُحرَّر', () async {
    final path = newPath();
    final lock = await RestoreCoordinator.acquireExclusive(path,
        timeout: const Duration(seconds: 3));

    final port = ReceivePort();
    addTearDown(port.close);
    final messages = _Messages(port);
    final isolate = await Isolate.spawn(_holdShared, [path, port.sendPort]);
    addTearDown(isolate.kill);
    final inbox = await messages.next() as SendPort;

    // لا 'opened' أثناء الحصرية.
    expect(await messages.next(timeout: const Duration(milliseconds: 400)),
        'timeout');

    await lock.release();
    expect(await messages.next(), 'opened');
    inbox.send('release');
    expect(await messages.next(), 'closed');
  });

  test('ملف قفل متبقٍّ لا يمنع الحصرية (القفل حالة نواة لا محتوى ملف)',
      () async {
    final path = newPath();
    await File(RestoreCoordinator.lockPathFor(path)).writeAsString('stale');
    final lock = await RestoreCoordinator.acquireExclusive(path,
        timeout: const Duration(seconds: 2));
    await lock.release();
    final again = await RestoreCoordinator.acquireExclusive(path,
        timeout: const Duration(seconds: 2));
    await again.release();
  });

  // ───────── عمليات منفصلة فعلية (Windows) ─────────

  Future<Process> startHolder(String path, String mode) async {
    final process = await Process.start(
      'dart',
      ['run', 'tool/restore_lock_holder.dart', path, mode],
      runInShell: true,
      workingDirectory: Directory.current.path,
    );
    final ready = Completer<void>();
    process.stdout.transform(utf8.decoder).listen((chunk) {
      if (chunk.contains('locked') && !ready.isCompleted) ready.complete();
    });
    final errors = StringBuffer();
    process.stderr.transform(utf8.decoder).listen(errors.write);
    try {
      await ready.future.timeout(const Duration(seconds: 60));
    } catch (_) {
      process.kill();
      throw StateError('لم تحصل العملية المنفصلة على القفل: $errors');
    }
    return process;
  }

  Future<void> releaseHolder(Process process) async {
    process.stdin.writeln('go');
    await process.stdin.flush();
    await process.exitCode.timeout(const Duration(seconds: 30));
  }

  test('عملية منفصلة بقفل مشترك تمنع الاستعادة الحصرية', () async {
    final path = newPath();
    final process = await startHolder(path, 'shared');
    addTearDown(() => process.kill());
    await expectLater(
      DatabaseScheduler.exclusive(path, () async {},
          lockTimeout: const Duration(milliseconds: 500)),
      throwsA(isA<RestoreLockTimeout>()),
    );
    await releaseHolder(process);
    await DatabaseScheduler.exclusive(path, () async {},
        lockTimeout: const Duration(seconds: 5));
  });

  test('عملية منفصلة بقفل حصري تمنع الاتصالات الجديدة', () async {
    final path = newPath();
    final process = await startHolder(path, 'exclusive');
    addTearDown(() => process.kill());
    await expectLater(
      RestoreCoordinator.acquireShared(path,
          timeout: const Duration(milliseconds: 500)),
      throwsA(isA<RestoreLockTimeout>()),
    );
    await releaseHolder(process);
    await RestoreCoordinator.acquireShared(path,
        timeout: const Duration(seconds: 5));
    await RestoreCoordinator.releaseShared(path);
  });

  test('الإنهاء القسري للعملية يحرر الأقفال', () async {
    final path = newPath();
    final process = await startHolder(path, 'shared');
    process.kill();
    await process.exitCode.timeout(const Duration(seconds: 30));
    await DatabaseScheduler.exclusive(path, () async {},
        lockTimeout: const Duration(seconds: 10));
  });

  test('طلب حصري معلّق لا يُجوَّع باتصالات مشتركة جديدة', () async {
    final path = newPath();
    final process = await startHolder(path, 'shared');
    addTearDown(() => process.kill());

    final exclusive = DatabaseScheduler.exclusive(path, () async {},
        lockTimeout: const Duration(seconds: 20));
    await Future<void>.delayed(const Duration(milliseconds: 500));

    await expectLater(
      RestoreCoordinator.acquireShared(path,
          timeout: const Duration(milliseconds: 400)),
      throwsA(isA<RestoreLockTimeout>()),
      reason: 'اتصال مشترك جديد تجاوز طلباً حصرياً معلّقاً',
    );
    await releaseHolder(process);
    await exclusive;
  });

  test('المسار القانوني يوحّد صيغ نفس الملف', () {
    final sep = Platform.pathSeparator;
    final a = '${env.dir.path}${sep}sub${sep}..${sep}coord.db';
    final b = '${env.dir.path}${sep}coord.db';
    expect(RestoreCoordinator.lockPathFor(a),
        RestoreCoordinator.lockPathFor(b));
  });
}

// R06: تنسيق الاستعادة عبر العزل بأقفال ملفات نظامية (لا mutex محلي).
@Tags(['integration'])
library;

import 'dart:async';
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
}

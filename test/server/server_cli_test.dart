import 'dart:async';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:wakeel_app/server/server_cli.dart';
import 'package:wakeel_app/server/server_runtime.dart';

class _Handle implements ServerCliHandle {
  _Handle(this.port, this.events);

  @override
  final int port;
  @override
  String get host => '127.0.0.1';
  final List<String> events;
  bool stopped = false;

  @override
  Future<void> stop() async {
    events.add('stop');
    stopped = true;
  }
}

void main() {
  const defaultPath = r'C:\default\wakeel_data_v2.db';

  group('تحليل أوامر وضع السيرفر', () {
    ServerCliConfig configOf(
      List<String> args, {
      Map<String, String> environment = const {},
    }) {
      final command = parseServerCli(args,
          defaultDatabasePath: defaultPath, environment: environment);
      return (command as ServerCliRun).config;
    }

    test('المسار الافتراضي والمنفذ الافتراضي', () {
      final config = configOf(const []);
      expect(config.databasePath, defaultPath);
      expect(config.port, ServerCliConfig.defaultPort);
      expect(ServerCliConfig.defaultPort, MilanoServerRuntime.defaultPort);
    });

    test('البيئة تغطي الافتراضي والأوامر تغطي البيئة', () {
      expect(
        configOf(const [], environment: {
          'MILANO_SERVER_DB': r'D:\env.db',
          'MILANO_SERVER_PORT': '5000',
        }).port,
        5000,
      );
      final config = configOf(['--db', r'E:\arg.db', '--port', '6000'],
          environment: {'MILANO_SERVER_DB': r'D:\env.db'});
      expect(config.databasePath, r'E:\arg.db');
      expect(config.port, 6000);
    });

    test('منفذ صفر مسموح (اختبارات)، والمنفذ غير الصالح مرفوض', () {
      expect(configOf(['--port', '0']).port, 0);
      for (final bad in ['-1', '65536', 'abc']) {
        expect(
          () => configOf(['--port', bad]),
          throwsA(isA<ServerCliUsageException>()),
          reason: bad,
        );
      }
      expect(
        () => configOf(const [], environment: {'MILANO_SERVER_PORT': 'abc'}),
        throwsA(isA<ServerCliUsageException>()),
      );
    });

    test('وسيط غير معروف أو قيمة مفقودة مرفوضان', () {
      expect(() => configOf(const ['--nope']),
          throwsA(isA<ServerCliUsageException>()));
      expect(() => configOf(const ['--database']),
          throwsA(isA<ServerCliUsageException>()));
    });

    test('مسار فارغ مرفوض', () {
      expect(
        () => configOf(const ['--database', '   ']),
        throwsA(isA<ServerCliUsageException>()),
      );
    });

    test('أمر تشفير القاعدة صريح، وحذف الأصل لا يأتي وحده', () {
      final command = parseServerCli(
          const ['--db', 'x.db', '--encrypt-database', '--discard-plaintext'],
          defaultDatabasePath: 'd.db', environment: const {}) as ServerCliRun;
      expect(command.config.encryptDatabase, true);
      expect(command.config.discardPlaintext, true);
      expect(
          () => parseServerCli(const ['--discard-plaintext'],
              defaultDatabasePath: 'd.db', environment: const {}),
          throwsA(isA<ServerCliUsageException>()));
    });

    test('المساعدة لا تتطلب مسار قاعدة بيانات', () {
      final command = parseServerCli(const ['--help'],
          defaultDatabasePath: defaultPath, environment: const {});
      expect(command, isA<ServerCliHelp>());
    });

    test('TLS وعنوان الاستماع من الأوامر والبيئة', () {
      final defaults = configOf(const []);
      expect(defaults.bindAddress, isNull);
      expect(defaults.allowLan, isFalse);
      expect(defaults.tlsConfigured, isFalse);

      final fromArgs = configOf(const [
        '--bind',
        '0.0.0.0',
        '--allow-lan',
        '--tls-cert',
        'server.pem',
        '--tls-key',
        'server-key.pem',
      ]);
      expect(fromArgs.bindAddress, InternetAddress.anyIPv4);
      expect(fromArgs.allowLan, isTrue);
      expect(fromArgs.tlsConfigured, isTrue);

      final fromEnv = configOf(const [], environment: {
        'MILANO_SERVER_BIND': '127.0.0.1',
        'MILANO_ALLOW_LAN': 'true',
        'MILANO_TLS_CERT': 'c.pem',
        'MILANO_TLS_KEY': 'k.pem',
      });
      expect(fromEnv.bindAddress, InternetAddress.loopbackIPv4);
      expect(fromEnv.allowLan, isTrue);
      expect(fromEnv.tlsConfigured, isTrue);
    });

    test('TLS ناقص أو عنوان غير صالح مرفوضان', () {
      expect(() => configOf(const ['--tls-cert', 'only.pem']),
          throwsA(isA<ServerCliUsageException>()));
      expect(() => configOf(const ['--tls-key', 'only.pem']),
          throwsA(isA<ServerCliUsageException>()));
      expect(() => configOf(const ['--bind', 'not-an-ip']),
          throwsA(isA<ServerCliUsageException>()));
    });

    test('الدور: primary افتراضي، وbackup من الأمر أو البيئة، وغيره مرفوض',
        () {
      expect(configOf(const []).isPrimary, true);
      expect(configOf(const ['--role', 'backup']).isPrimary, false);
      expect(
        configOf(const [], environment: {'MILANO_SERVER_ROLE': 'backup'})
            .serverRole,
        'backup',
      );
      expect(() => configOf(const ['--role', 'watcher']),
          throwsA(isA<ServerCliUsageException>()));
    });
  });

  group('تشغيل السيرفر بلا واجهة', () {
    test('المساعدة تطبع الاستخدام وتنجح', () async {
      final lines = <String>[];
      final code = await runServerCli(
        args: const ['--help'],
        defaultDatabasePath: defaultPath,
        start: (_) => fail('لا يُبدأ السيرفر مع --help'),
        shutdown: Completer<void>().future,
        log: lines.add,
      );
      expect(code, 0);
      expect(lines.join('\n'), contains('--database'));
    });

    test('خطأ الاستخدام يرجع 64 بلا بدء السيرفر', () async {
      final lines = <String>[];
      final code = await runServerCli(
        args: const ['--nope'],
        defaultDatabasePath: defaultPath,
        start: (_) => fail('لا يُبدأ السيرفر مع أمر خاطئ'),
        shutdown: Completer<void>().future,
        log: lines.add,
      );
      expect(code, 64);
      expect(lines.first, contains('--nope'));
    });

    test('يبدأ ثم ينتظر الإيقاف ويوقف بالترتيب ويكتب منفذاً فقط', () async {
      final events = <String>[];
      final lines = <String>[];
      final shutdown = Completer<void>();
      final run = runServerCli(
        args: const ['--database', r'C:\secret\wakeel.db', '--port', '1234'],
        defaultDatabasePath: defaultPath,
        start: (config) async {
          events.add('start:${config.port}');
          return _Handle(1234, events);
        },
        shutdown: shutdown.future,
        log: lines.add,
      );

      await Future<void>.delayed(Duration.zero);
      expect(events, ['start:1234']);
      shutdown.complete();
      expect(await run, 0);
      expect(events, ['start:1234', 'stop']);
      final text = lines.join('\n');
      expect(text, contains('127.0.0.1:1234'));
      expect(text, isNot(contains(r'C:\secret')));
    });

    test('فشل البدء يرجع 1 بلا مسار في السجل', () async {
      final lines = <String>[];
      final code = await runServerCli(
        args: const ['--database', r'C:\secret\wakeel.db'],
        defaultDatabasePath: defaultPath,
        start: (_) async => throw StateError(r'فشل على C:\secret\wakeel.db'),
        shutdown: Completer<void>().future,
        log: lines.add,
      );
      expect(code, 1);
      expect(lines.join('\n'), isNot(contains(r'C:\secret')));
      expect(lines.join('\n'), contains('StateError'));
    });

    test('فشل الإيقاف يرجع 1', () async {
      final code = await runServerCli(
        args: const [],
        defaultDatabasePath: defaultPath,
        start: (_) async => _FailingStop(),
        shutdown: Future<void>.value(),
        log: (_) {},
      );
      expect(code, 1);
    });
  });
}

class _FailingStop implements ServerCliHandle {
  @override
  int get port => 0;

  @override
  String get host => '127.0.0.1';

  @override
  Future<void> stop() async => throw StateError('stop failed');
}

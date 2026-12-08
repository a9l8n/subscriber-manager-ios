// M11-R R08: هارنس انهيار حقيقي — عملية Dart مستقلة تُنهى قسرياً
// (TerminateProcess) عند نقطة journal/rename، ثم recovery في عملية أخرى.
@Tags(['integration'])
library;

import 'dart:convert';
import 'dart:io';

import 'package:cryptography/cryptography.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';
import 'package:wakeel_app/data/backup/restore_service.dart';
import 'package:wakeel_app/data/crypto/database_cipher.dart';
import 'package:wakeel_app/data/crypto/key_manager.dart';

import '../support/relational_env.dart';

Future<String> _sha256File(String path) async {
  final digest = await Sha256().hash(await File(path).readAsBytes());
  return digest.bytes.map((b) => b.toRadixString(16).padLeft(2, '0')).join();
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUpAll(() {
    sqfliteFfiInit();
    databaseFactory = databaseFactoryFfi;
  });

  late RelationalEnv env;
  setUp(() async {
    env = RelationalEnv();
    await env.setUp();
  });
  tearDown(() => env.tearDown());

  for (final phase in const [
    'journal-prepared',
    'moved-before',
    'moved-staging',
  ]) {
    test('انهيار حقيقي عند $phase واستعادة مستقلة', () async {
      final sep = Platform.pathSeparator;
      final dir = env.dir.path;
      final targetPath = '$dir${sep}target.db';
      final stagingPath = '$dir${sep}staging.db';
      final cipher = SqlCipherDatabaseCipher(factory: databaseFactory);
      final key = DatabaseKeyService(MemoryKeyManager()).generateKey();

      // قاعدة هدف مشفّرة حقيقية + staging مشفّر يحمل علامة.
      final target = await cipher.openEncrypted(targetPath, key: key);
      await target.execute('CREATE TABLE transactions (id TEXT PRIMARY KEY)');
      await target.insert('transactions', {'id': 'h1'});
      await target.execute('CREATE TABLE settings (key TEXT PRIMARY KEY)');
      await target.close();
      await File(targetPath).copy(stagingPath);
      final staging = await cipher.openEncrypted(stagingPath, key: key);
      await staging.insert('settings', {'key': 'harness-marker'});
      await staging.close();
      final stagingSha = await _sha256File(stagingPath);

      final marker = File('$dir${sep}reached-$phase');
      final crash = await Process.start(
        'dart',
        ['tool/restore_crash_child.dart', dir, phase, stagingSha],
        runInShell: true,
        workingDirectory: Directory.current.path,
      );
      crash.stdout.drain<void>();
      final errors = StringBuffer();
      crash.stderr.transform(utf8.decoder).listen(errors.write);

      final deadline = DateTime.now().add(const Duration(seconds: 120));
      while (!marker.existsSync() && DateTime.now().isBefore(deadline)) {
        await Future<void>.delayed(const Duration(milliseconds: 200));
      }
      expect(marker.existsSync(), isTrue,
          reason: 'لم تصل العملية للنقطة $phase: $errors');
      final crashCode =
          await crash.exitCode.timeout(const Duration(seconds: 60));
      expect(crashCode, isNot(0), reason: 'لم تُنهَ العملية قسرياً');
      final crashPid = int.parse(marker.readAsStringSync().trim());
      expect(crashPid, isNot(pid), reason: 'ليست عملية مستقلة');

      // recovery في عملية أخرى (هذه العملية) بعد موت العملية الفرعية.
      final service = RestoreService(
        targetPath: targetPath,
        stagingPath: stagingPath,
        currentAgentId: 'agent',
      );
      final first = await service.recover();
      final second = await service.recover();

      final db = await cipher.openEncrypted(targetPath, key: key);
      String integrity;
      int txCount;
      bool markerPresent;
      try {
        integrity =
            '${(await db.rawQuery('PRAGMA integrity_check')).first.values.first}';
        txCount = (await db.query('transactions')).length;
        markerPresent = (await db.query('settings',
                where: 'key = ?', whereArgs: ['harness-marker']))
            .isNotEmpty;
      } finally {
        await db.close();
      }

      var wrongKeyRejected = false;
      try {
        final wrong =
            await cipher.openEncrypted(targetPath, key: List<int>.filled(32, 9));
        await wrong.close();
      } catch (_) {
        wrongKeyRejected = true;
      }

      expect(integrity, 'ok');
      expect(txCount, 1, reason: 'فقدت أو تكررت معاملة');
      expect(wrongKeyRejected, isTrue);
      expect(markerPresent, phase == 'moved-staging',
          reason: 'حالة مختلطة بين القاعدتين');
      expect(second, anyOf('already-rolled-back', 'already-done'),
          reason: 'تكرار recovery ليس آمناً: $second');

      // ignore: avoid_print
      print('CRASH|phase=$phase|crashPid=$crashPid|parentPid=$pid'
          '|first=$first|second=$second|marker=$markerPresent|tx=$txCount');
    }, timeout: const Timeout(Duration(minutes: 6)));
  }
}

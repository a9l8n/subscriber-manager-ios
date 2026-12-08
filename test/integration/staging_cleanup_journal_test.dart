// Phase C: أمان سجل التنظيف (تزامن، فشل كتابة، تلف، مسارات، حذف محمي).
@Tags(['integration'])
library;

import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:isolate';

import 'package:flutter_test/flutter_test.dart';
import 'package:wakeel_app/data/backup/staging_cleanup_journal.dart';
import 'package:wakeel_app/data/backup/storage_operations.dart';

/// عزل مستقل يسجّل مدخلاً واحداً في نفس السجل.
Future<void> _recordInIsolate(List<Object?> args) async {
  final journalPath = args[0] as String;
  final entryPath = args[1] as String;
  final journal = StagingCleanupJournal(
      path: journalPath, storage: const IoStorageOperations());
  await journal.record(StagingCleanupEntry(
    path: entryPath,
    kind: 'restore-staging',
    root: File(entryPath).parent.path,
    recordedAt: 'isolate',
  ));
}

class _FaultyStorage implements StorageOperations {
  _FaultyStorage(this.inner,
      {this.failWrite = false,
      this.failFlush = false,
      this.failRenameTo,
      this.failDeleteFor});
  final StorageOperations inner;
  final bool failWrite;
  final bool failFlush;
  final String? failRenameTo;
  final String? failDeleteFor;

  @override
  Future<bool> exists(String path) => inner.exists(path);

  @override
  Future<List<int>> readBytes(String path) => inner.readBytes(path);

  @override
  Future<void> writeBytes(String path, List<int> bytes, {bool flush = true}) async {
    if (failWrite) throw StorageFailure('write', path, 'injected');
    if (failFlush && flush) {
      await inner.writeBytes(path, bytes, flush: false);
      throw StorageFailure('write', path, 'flush');
    }
    return inner.writeBytes(path, bytes, flush: flush);
  }

  @override
  Future<void> rename(String from, String to) async {
    if (failRenameTo != null && to == failRenameTo) {
      throw StorageFailure('rename', to, 'injected');
    }
    return inner.rename(from, to);
  }

  @override
  Future<void> delete(String path) async {
    if (failDeleteFor == path) {
      throw StorageFailure('delete', path, 'injected');
    }
    return inner.delete(path);
  }
}

void main() {
  late Directory dir;

  setUp(() => dir = Directory.systemTemp.createTempSync('wakeel_journal_'));
  tearDown(() => dir.deleteSync(recursive: true));

  String p(String name) => '${dir.path}${Platform.pathSeparator}$name';
  String journalPath() => p('journal.json');

  StagingCleanupEntry entry(String path, {String kind = 'restore-staging'}) =>
      StagingCleanupEntry(
          path: path,
          kind: kind,
          root: dir.path,
          recordedAt: 'test');

  Future<void> writeJournal(List<StagingCleanupEntry> entries) =>
      File(journalPath()).writeAsString(jsonEncode({
        'version': 1,
        'entries': [for (final e in entries) e.toJson()],
      }));

  test('تحديثات متزامنة في نفس العزل لا تفقد أي مدخل', () async {
    final journal = StagingCleanupJournal(
        path: journalPath(), storage: const IoStorageOperations());
    await Future.wait([
      for (var i = 0; i < 8; i++) journal.record(entry(p('staging-$i.db'))),
    ]);
    final pending = await journal.pending();
    expect(pending, hasLength(8));
    expect(pending.map((e) => e.path).toSet(),
        {for (var i = 0; i < 8; i++) p('staging-$i.db')});
  });

  test('عزلتان تكتبان في نفس السجل بلا فقدان', () async {
    final journal = StagingCleanupJournal(
        path: journalPath(), storage: const IoStorageOperations());
    final exits = <Future<void>>[];
    for (var i = 0; i < 2; i++) {
      final port = ReceivePort();
      final isolate =
          await Isolate.spawn(_recordInIsolate, [journalPath(), p('iso-$i.db')]);
      isolate.addOnExitListener(port.sendPort);
      exits.add(port.first.then((_) => port.close()));
    }
    await Future.wait(exits);
    expect(await journal.pending(), hasLength(2));
  });

  test('فشل كتابة/flush/rename أثناء التسجيل لا يُتلف السجل القائم', () async {
    final real = StagingCleanupJournal(
        path: journalPath(), storage: const IoStorageOperations());
    final seeded = entry(p('seeded.db'));
    await real.record(seeded);

    for (final faulty in [
      _FaultyStorage(const IoStorageOperations(), failWrite: true),
      _FaultyStorage(const IoStorageOperations(), failFlush: true),
      _FaultyStorage(const IoStorageOperations(),
          failRenameTo: journalPath()),
    ]) {
      final journal = StagingCleanupJournal(
          path: journalPath(), storage: faulty);
      await expectLater(
          journal.record(entry(p('new.db'))), throwsA(isA<StorageFailure>()));
      expect(await real.pending(), hasLength(1),
          reason: 'تلف السجل القائم بعد فشل الكتابة');
      expect((await real.pending()).single.path, seeded.path);
    }

    await real.record(entry(p('new.db')));
    expect(await real.pending(), hasLength(2));
  });

  test('سجل تالف يُرفض ولا يُحذف معه شيء', () async {
    final staging = File(p('staging.db'))..writeAsStringSync('PLAINTEXT');
    await File(journalPath()).writeAsString('{not json');
    final journal = StagingCleanupJournal(
        path: journalPath(), storage: const IoStorageOperations());
    await expectLater(journal.recover(protectedPath: p('target.db'),
            isAllowed: (_) => true),
        throwsA(isA<StagingCleanupJournalException>()));
    expect(staging.existsSync(), isTrue);
    expect(File(journalPath()).existsSync(), isTrue);
  });

  test('التجاوز وjunction والرمزية إلى الملفات المحمية تُرفض', () async {
    final protectedDir = Directory(p('protected'))..createSync();
    final target = File('${protectedDir.path}${Platform.pathSeparator}target.db')
      ..writeAsStringSync('ACTIVE');
    final rollback = File('${target.path}.before-restore-x')
      ..writeAsStringSync('ROLLBACK');
    final staging = File(p('staging.db'))..writeAsStringSync('STAGING');

    final junction = p('junction');
    final created = Process.runSync(
        'cmd', ['/c', 'mklink', '/J', junction, protectedDir.path]);
    final hasJunction = created.exitCode == 0;
    addTearDown(() {
      if (hasJunction) Directory(junction).deleteSync();
    });

    final entries = <StagingCleanupEntry>[
      // تجاوز مسار: يطابق الهدف بعد التطبيع.
      entry('${protectedDir.path}${Platform.pathSeparator}..'
          '${Platform.pathSeparator}protected${Platform.pathSeparator}target.db'),
      entry(staging.path),
    ];
    if (hasJunction) {
      entries.add(entry(
          '$junction${Platform.pathSeparator}target.db'));
      entries.add(entry(
          '$junction${Platform.pathSeparator}target.db.before-restore-x'));
    }
    await writeJournal(entries);

    final journal = StagingCleanupJournal(
        path: journalPath(), storage: const IoStorageOperations());
    final report = await journal.recover(
        protectedPath: target.path, isAllowed: (_) => true);

    expect(report.deleted, [staging.path]);
    expect(target.readAsStringSync(), 'ACTIVE');
    expect(rollback.existsSync(), isTrue);
    expect(rollback.readAsStringSync(), 'ROLLBACK');
    expect(report.refused, contains(entries.first.path));
    if (hasJunction) {
      expect(report.refused, contains('$junction${Platform.pathSeparator}target.db'));
    }
  });

  test('فشل الحذف يبقى في السجل ثم يُستعاد مرة واحدة فقط', () async {
    final staging = File(p('staging.db'))..writeAsStringSync('PLAINTEXT');
    await writeJournal([entry(staging.path)]);

    final failing = StagingCleanupJournal(
        path: journalPath(),
        storage: _FaultyStorage(const IoStorageOperations(),
            failDeleteFor: staging.path));
    final first = await failing.recover(
        protectedPath: p('target.db'), isAllowed: (_) => true);
    expect(first.deleted, isEmpty);
    expect(first.remaining, hasLength(1));
    expect(staging.existsSync(), isTrue);
    expect(File(journalPath()).existsSync(), isTrue);

    final real = StagingCleanupJournal(
        path: journalPath(), storage: const IoStorageOperations());
    final second =
        await real.recover(protectedPath: p('target.db'), isAllowed: (_) => true);
    expect(second.deleted, [staging.path]);
    expect(staging.existsSync(), isFalse);
    expect(File(journalPath()).existsSync(), isFalse);

    final third =
        await real.recover(protectedPath: p('target.db'), isAllowed: (_) => true);
    expect(third.deleted, isEmpty);
  });

  test('فشل إعادة كتابة السجل بعد الحذف لا يكرر الحذف ولا يمس المحمي', () async {
    final staging = File(p('staging.db'))..writeAsStringSync('PLAINTEXT');
    final target = File(p('target.db'))..writeAsStringSync('ACTIVE');
    await writeJournal([entry(staging.path), entry(target.path)]);

    final failing = StagingCleanupJournal(
        path: journalPath(),
        storage: _FaultyStorage(const IoStorageOperations(),
            failRenameTo: journalPath()));
    await expectLater(
        failing.recover(protectedPath: target.path, isAllowed: (_) => true),
        throwsA(isA<StorageFailure>()));
    expect(staging.existsSync(), isFalse);
    expect(target.readAsStringSync(), 'ACTIVE');
    expect(File(journalPath()).existsSync(), isTrue);

    final real = StagingCleanupJournal(
        path: journalPath(), storage: const IoStorageOperations());
    final again =
        await real.recover(protectedPath: target.path, isAllowed: (_) => true);
    expect(again.deleted, isEmpty, reason: 'حُذف الملف مرتين');
    expect(again.refused, [target.path]);
    expect(target.readAsStringSync(), 'ACTIVE');
  });
}

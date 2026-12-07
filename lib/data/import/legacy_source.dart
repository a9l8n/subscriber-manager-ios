import 'dart:convert';
import 'dart:io';

import 'package:cryptography/cryptography.dart';
import 'package:sqflite/sqflite.dart';

import '../db/database_scheduler.dart';

class LegacySourceException implements Exception {
  final String message;
  const LegacySourceException(this.message);
  @override
  String toString() => 'LegacySourceException($message)';
}

/// الصف الرئيسي موجود لكن لا يمكن قراءته/فكّه، ولا يوجد بديل مقبول تلقائياً.
class LegacySourceCorrupted extends LegacySourceException {
  final List<String> availableRecoveryRows;
  const LegacySourceCorrupted(String message,
      {this.availableRecoveryRows = const []})
      : super(message);
}

/// تغيّر المصدر بين التقرير الجاف والتنفيذ.
class LegacySourceChanged extends LegacySourceException {
  final String expected;
  final String actual;
  const LegacySourceChanged(this.expected, this.actual)
      : super('تغيّر المصدر منذ التقرير الجاف: $expected != $actual');
}

/// لقطة قراءة ثابتة من القاعدة القديمة (بما فيها WAL الملتزم).
class LegacySnapshot {
  const LegacySnapshot({
    required this.path,
    required this.rawJson,
    required this.fingerprint,
    required this.state,
    required this.schemaVersion,
    required this.recoveryRows,
  });

  final String path;
  final String rawJson;
  final String fingerprint;
  final Map<String, dynamic> state;
  final int schemaVersion;
  final List<String> recoveryRows;
}

/// قارئ القاعدة القديمة **للقراءة فقط**.
///
/// - لا يفتحها للكتابة أبداً، ولا يشغّل أي ترحيل عليها.
/// - كل القراءات داخل معاملة قراءة واحدة، فتحصل على لقطة متسقة تشمل
///   الصفحات الملتزمة في WAL إن وُجدت.
class LegacySource {
  const LegacySource(this.path);

  final String path;

  static Future<String> sha256Hex(List<int> bytes) async {
    final hash = await Sha256().hash(bytes);
    return hash.bytes.map((b) => b.toRadixString(16).padLeft(2, '0')).join();
  }

  Future<LegacySnapshot> readSnapshot() async {
    final file = File(path);
    if (!await file.exists()) {
      throw LegacySourceException('ملف القاعدة القديمة غير موجود: $path');
    }
    final db = await openDatabase(path,
        readOnly: true, singleInstance: false);
    try {
      return await DatabaseScheduler.onConnection(db, () async {
      await db.execute('BEGIN');
      final rows = await db.query('app_state',
          where: 'id = ?', whereArgs: ['app'], limit: 1);
      final versionRows = await db.rawQuery('PRAGMA user_version');
      final recovery = <String>[];
      try {
        final prev = await db.query('app_state',
            where: 'id = ?', whereArgs: ['app_prev'], limit: 1);
        if (prev.isNotEmpty) recovery.add('app_prev');
        final tables = await db.rawQuery(
            "SELECT name FROM sqlite_master WHERE type='table' AND name='app_backup_history'");
        if (tables.isNotEmpty) {
          final count = await db.rawQuery(
              'SELECT COUNT(*) AS n FROM app_backup_history');
          final n = ((count.first['n'] as num?) ?? 0).toInt();
          if (n > 0) recovery.add('app_backup_history:$n');
        }
      } catch (_) {
        // مخطط قديم بلا جداول الاستعادة: لا نفشل القراءة الأساسية.
      }
      await db.execute('COMMIT');

      final schemaVersion =
          ((versionRows.first['user_version'] as num?) ?? 0).toInt();
      if (rows.isEmpty) {
        throw LegacySourceCorrupted(
          'لا يوجد صف الحالة الرئيسي (app)',
          availableRecoveryRows: recovery,
        );
      }
      final rawJson = '${rows.first['json']}';
      final fingerprint = await sha256Hex(utf8.encode(rawJson));
      Object? decoded;
      try {
        decoded = jsonDecode(rawJson);
      } catch (_) {
        decoded = null;
      }
      if (decoded is! Map) {
        throw LegacySourceCorrupted(
          'صف الحالة الرئيسي ليس JSON صالحاً لكائن',
          availableRecoveryRows: recovery,
        );
      }
      return LegacySnapshot(
        path: path,
        rawJson: rawJson,
        fingerprint: fingerprint,
        state: Map<String, dynamic>.from(decoded),
        schemaVersion: schemaVersion,
        recoveryRows: recovery,
      );
      });
    } finally {
      await db.close();
    }
  }
}

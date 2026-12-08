import 'dart:io';

import 'package:sqflite/sqflite.dart';

import '../db/migration.dart';
import '../db/migration_runner.dart';
import 'database_cipher.dart';
import 'key_contract.dart';

class EncryptedMigrationResult {
  const EncryptedMigrationResult({
    required this.tables,
    required this.rowCounts,
  });
  final List<String> tables;
  final Map<String, int> rowCounts;
}

/// يهاجر قاعدة علائقية غير مشفرة إلى قاعدة مشفرة، بأمان:
///
/// 1. يرفض إن لم يوجد مفتاح أو محرك تشفير (لا رجوع صامت، لا حذف).
/// 2. يكتب في ملف جزئي فقط، ولا يلمس المصدر.
/// 3. تحقق: أعداد صفوف كل جدول، integrity_check، foreign_key_check.
/// 4. الاستبدال الذري (rename) بعد النجاح فقط؛ المصدر يبقى.
/// 5. أي فشل/انقطاع: المصدر سليم، والجزئي يبقى للمراجعة ولا يُحذف.
class EncryptedDatabaseMigration {
  EncryptedDatabaseMigration({
    required this.cipher,
    required this.keyService,
    required this.migrations,
    DateTime Function()? now,
  }) : _now = now ?? DateTime.now;

  final DatabaseCipher cipher;
  final DatabaseKeyService keyService;
  final List<Migration> migrations;
  final DateTime Function() _now;

  Future<EncryptedMigrationResult> run({
    required String plaintextPath,
    required String encryptedPath,
    Future<void> Function(String stage, Map<String, int> counts)? onStage,
  }) async {
    if (plaintextPath == encryptedPath) {
      throw ArgumentError('مسار المصدر والهدف واحد');
    }
    final sourceFile = File(plaintextPath);
    if (!await sourceFile.exists()) {
      throw StateError('قاعدة المصدر غير موجودة: $plaintextPath');
    }
    // لا توليد تلقائي: قاعدة موجودة تحتاج مفتاحها الأصلي.
    final key = await keyService.requireExistingKey();

    final finalFile = File(encryptedPath);
    if (await finalFile.exists()) {
      throw StateError('الهدف موجود مسبقاً ولا يُستبدل: $encryptedPath');
    }
    final partialPath = '$encryptedPath.partial';
    final partial = File(partialPath);
    if (await partial.exists()) {
      // بقايا محاولة سابقة: تُحفظ ولا تُحذف.
      final stamp = _now().toUtc().toIso8601String().replaceAll(':', '-');
      await partial.rename('$partialPath.stale-$stamp');
    }

    Database? encrypted;
    Database? source;
    try {
      encrypted = await cipher.openEncrypted(partialPath, key: key);
      await MigrationRunner(db: encrypted, migrations: migrations).run();

      source = await openDatabase(plaintextPath,
          readOnly: true, singleInstance: false);
      final tableRows = await source.rawQuery('''
        SELECT name FROM sqlite_master
        WHERE type = 'table' AND name NOT LIKE 'sqlite_%'
          AND name <> 'schema_migrations'
        ORDER BY rowid ASC
      ''');
      final tables = [for (final row in tableRows) '${row['name']}'];
      if (tables.isEmpty) {
        throw StateError('المصدر بلا جداول');
      }

      final counts = <String, int>{};
      // المفاتيح الأجنبية تُفحص بعد النسخ؛ الترتيب في المصدر ليس مضموناً للأب قبل الابن.
      await encrypted.execute('PRAGMA foreign_keys = OFF');
      await encrypted.transaction((txn) async {
        for (final table in tables) {
          final rows = await source!.query(table);
          for (final row in rows) {
            await txn.insert(table, row);
          }
          counts[table] = rows.length;
        }
      });
      await encrypted.execute('PRAGMA foreign_keys = ON');

      await onStage?.call('copied', counts);

      for (final entry in counts.entries) {
        final result =
            await encrypted.rawQuery('SELECT COUNT(*) AS n FROM ${entry.key}');
        final actual = ((result.first['n'] as num?) ?? 0).toInt();
        if (actual != entry.value) {
          throw StateError(
              'عدد صفوف ${entry.key} مختلف: $actual != ${entry.value}');
        }
      }
      final integrity = await encrypted.rawQuery('PRAGMA integrity_check');
      final integrityValue = integrity.isEmpty
          ? 'unknown'
          : '${integrity.first.values.first}';
      if (integrityValue.toLowerCase() != 'ok') {
        throw StateError('integrity_check فشل: $integrityValue');
      }
      final fk = await encrypted.rawQuery('PRAGMA foreign_key_check');
      if (fk.isNotEmpty) {
        throw StateError('foreign_key_check: ${fk.length} مخالفة');
      }

      await encrypted.close();
      encrypted = null;
      await File(partialPath).rename(encryptedPath);
      return EncryptedMigrationResult(tables: tables, rowCounts: counts);
    } finally {
      try {
        await encrypted?.close();
      } catch (_) {}
      try {
        await source?.close();
      } catch (_) {}
      // لا حذف للمصدر ولا للجزئي عند الفشل.
    }
  }
}

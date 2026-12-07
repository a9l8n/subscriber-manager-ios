import 'dart:convert';

import 'package:cryptography/cryptography.dart';
import 'package:sqflite/sqflite.dart';

/// ترحيل واحد: إصدار متزايد + اسم + أوامر SQL.
///
/// البصمة تُحسب من الإصدار والاسم والنص الحرفي للأوامر، فإي تعديل على ترحيل
/// مُطبَّق سابقاً يُرفض بدل أن يُطبَّق بصمت على قاعدة مختلفة.
class Migration {
  Migration({
    required this.version,
    required this.name,
    required this.statements,
  }) : assert(version > 0),
       assert(statements.length > 0);

  final int version;
  final String name;
  final List<String> statements;

  String get canonicalSql => 'v$version|$name|\n${statements.join(';\n')}';

  Future<String> checksum() async {
    final hash = await Sha256().hash(utf8.encode(canonicalSql));
    return hash.bytes
        .map((b) => b.toRadixString(16).padLeft(2, '0'))
        .join();
  }

  /// تُنفَّذ الأوامر داخل معاملة واحدة يديرها [MigrationRunner].
  Future<void> apply(DatabaseExecutor db) async {
    for (final sql in statements) {
      await db.execute(sql);
    }
  }
}

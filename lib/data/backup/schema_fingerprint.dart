import 'dart:convert';

import 'package:cryptography/cryptography.dart';
import 'package:sqflite/sqflite.dart';

/// بصمة مخطط القاعدة: كل الكائنات العلائقية (جداول، فهارس، مشغلات، عروض)
/// بأسمائها وتعريفاتها. تُخزَّن في manifest النسخة، فتكشف فقدان مشغّل أو فهرس
/// أو تغيير قيد حتى لو تطابقت أعداد الصفوف والبصمة المالية.
///
/// لا تشمل جداول `sqlite_*` الداخلية؛ تسلسل AUTOINCREMENT يُنقل ويُختبر
/// منفصلاً.
class SchemaFingerprint {
  const SchemaFingerprint._();

  static Future<List<Map<String, Object?>>> snapshot(DatabaseExecutor db) =>
      db.rawQuery('''
        SELECT type, name, tbl_name, sql FROM sqlite_master
        WHERE name NOT LIKE 'sqlite_%' ORDER BY type, name
      ''');

  static Future<String> of(DatabaseExecutor db) async =>
      hash(await snapshot(db));

  static Future<String> hash(Object? data) async {
    // ترتيب مفاتيح ثابت: JSON مبني من قيم sqlite_master المرتبة.
    final digest = await Sha256().hash(utf8.encode(jsonEncode(data)));
    return digest.bytes.map((b) => b.toRadixString(16).padLeft(2, '0')).join();
  }
}

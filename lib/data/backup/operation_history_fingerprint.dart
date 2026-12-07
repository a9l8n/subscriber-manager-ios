import 'package:sqflite/sqflite.dart';

/// بصمة سلسلة أحداث العمليات الدائمة (`operation_events`) لسجل عمليات لا طوابع/أعداد فقط:
/// - watermark = أكبر id.
/// - chain = تدحرج حتمي على (id, op_id, event, detail, at) بالترتيب.
///
/// تكشف انحراف التاريخ (تعديل حدث قديم) عند مقارنة بادئة السلسلة.
class OperationHistoryFingerprint {
  const OperationHistoryFingerprint._();

  static Future<({int watermark, String chain})> of(
    DatabaseExecutor db, {
    int? upTo,
  }) async {
    final rows = await db.query(
      'operation_events',
      where: upTo == null ? null : 'id <= ?',
      whereArgs: upTo == null ? null : [upTo],
      orderBy: 'id ASC',
    );
    var h1 = 0x811c9dc5;
    var h2 = 0x01000193;
    var watermark = 0;
    for (final row in rows) {
      final material =
          '${row['id']}|${row['op_id']}|${row['event']}|${row['detail_json'] ?? ''}|${row['at']}';
      h1 = _fnv(h1, material);
      h2 = _fnv(h2, '${material.length}:$material');
      watermark = ((row['id'] as num?) ?? watermark).toInt();
    }
    return (watermark: watermark, chain: '${_hex(h1)}${_hex(h2)}');
  }

  static int _fnv(int seed, String text) {
    var hash = seed;
    for (final unit in text.codeUnits) {
      hash ^= unit;
      hash = (hash * 0x01000193) & 0xFFFFFFFF;
    }
    return hash;
  }

  static String _hex(int value) => value.toRadixString(16).padLeft(8, '0');
}

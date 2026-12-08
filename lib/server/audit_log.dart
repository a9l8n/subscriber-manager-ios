import 'dart:convert';

import 'package:sqflite/sqflite.dart';

import 'api_tokens.dart';
import 'clock.dart';

/// مدخل سجل تدقيق واحد.
class AuditEntry {
  const AuditEntry(this._row);

  final Map<String, Object?> _row;

  int get seq => (_row['seq'] as num).toInt();
  String get at => '${_row['at']}';
  String? get actor => _row['actor'] as String?;
  String? get sessionId => _row['session_id'] as String?;
  String get action => '${_row['action']}';
  String? get resource => _row['resource'] as String?;
  String get outcome => '${_row['outcome']}';
  String? get detailJson => _row['detail_json'] as String?;
  String? get requestId => _row['request_id'] as String?;

  Map<String, Object?> toJson() => {
        'seq': seq,
        'at': at,
        if (actor != null) 'actor': actor,
        if (sessionId != null) 'sessionId': sessionId,
        'action': action,
        if (resource != null) 'resource': resource,
        'outcome': outcome,
        if (detailJson != null) 'detail': jsonDecode(detailJson!),
        if (requestId != null) 'requestId': requestId,
      };
}

/// سجل تدقيق دائم: إلحاق فقط، بلا تعديل أو حذف.
///
/// لا يُكتب أي سرّ: المفاتيح الحساسة تُستبدل، والرموز المكتشفة بالشكل تُستبدل،
/// والتفاصيل الطويلة تُقصّ. السجل لا يُستخدم لتخزين الحمولات الكاملة.
class AuditLog {
  AuditLog(this._db, {Clock? clock, this.maxDetailChars = 2000})
      : _clock = clock ?? systemClock;

  final DatabaseExecutor _db;
  final Clock _clock;
  final int maxDetailChars;

  static const String _redacted = '[redacted]';

  static bool _isSecretKey(String key) {
    final k = key.toLowerCase().replaceAll(RegExp(r'[_-]'), '');
    const sensitive = {
      'password',
      'pass',
      'passphrase',
      'token',
      'accesstoken',
      'refreshtoken',
      'authorization',
      'secret',
      'apikey',
      'pairingcode',
      'code',
      'privatekey',
      'sessiontoken',
    };
    if (sensitive.contains(k)) return true;
    return k.contains('password') ||
        k.contains('secret') ||
        k.contains('token') ||
        k.contains('apikey');
  }

  /// تنقية تفاصيل التدقيق: لا أسرار بالمفتاح ولا بالشكل.
  static Object? sanitize(Object? value) {
    if (value is Map) {
      return {
        for (final entry in value.entries)
          '${entry.key}': _isSecretKey('${entry.key}')
              ? _redacted
              : sanitize(entry.value),
      };
    }
    if (value is List) return [for (final v in value) sanitize(v)];
    if (value is String && ApiTokens.looksLikeToken(value)) return _redacted;
    return value;
  }

  Future<void> append({
    required String action,
    required String outcome,
    String? actor,
    String? sessionId,
    String? resource,
    Map<String, Object?>? detail,
    String? requestId,
  }) async {
    String? detailJson;
    if (detail != null && detail.isNotEmpty) {
      var text = jsonEncode(sanitize(detail));
      if (text.length > maxDetailChars) {
        text = '${text.substring(0, maxDetailChars)}…';
      }
      detailJson = text;
    }
    await _db.insert('api_audit_log', {
      'at': isoStamp(_clock()),
      'actor': actor,
      'session_id': sessionId,
      'action': action,
      'resource': resource,
      'outcome': outcome,
      'detail_json': detailJson,
      'request_id': requestId,
    });
  }

  Future<({List<AuditEntry> items, int total})> page({
    int offset = 0,
    int limit = 50,
  }) async {
    final total = Sqflite.firstIntValue(
            await _db.rawQuery('SELECT COUNT(*) FROM api_audit_log')) ??
        0;
    final rows = await _db.query(
      'api_audit_log',
      orderBy: 'seq DESC',
      limit: limit,
      offset: offset,
    );
    return (items: rows.map(AuditEntry.new).toList(), total: total);
  }
}

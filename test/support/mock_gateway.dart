// خادم وهمي لعقد MILANO Connect v1 (للاختبارات فقط — لا يرسل أي رسالة حقيقية).
import 'dart:convert';

import 'package:http/http.dart' as http;
import 'package:http/testing.dart';

class MockGateway {
  String token = 'secret';
  bool paused = false;
  String waState = 'connected';
  bool offline = false;
  List<String> capabilities = [
    'messages', 'cancel', 'cancel_by', 'pause', 'sync_subscribers', 'dry_run', 'retry'
  ];
  final Map<String, Map<String, dynamic>> byKey = {};
  final List<String> sentLog = []; // ما «أُرسل» فعلاً (للتحقق من عدم التكرار)
  final Map<String, Map<String, dynamic>> subscribers = {}; // آخر مزامنة لكل مشترك
  final Set<String> cancelRequests = {};
  final Map<String, int> docVersions = {};
  int maxStalenessMinutes = 24 * 60;
  int requests = 0;
  int _seq = 0;

  MockClient get client => MockClient(_handle);

  http.Response _json(int code, Object body) =>
      http.Response.bytes(utf8.encode(jsonEncode(body)), code,
          headers: {'content-type': 'application/json'});

  http.Response _err(int code, String c) =>
      _json(code, {'error': {'code': c, 'message': c}});

  Future<http.Response> _handle(http.Request r) async {
    requests++;
    if (offline) throw http.ClientException('offline');
    if (r.headers['Authorization'] != 'Bearer $token') return _err(401, 'auth');
    final p = r.url.path;
    if (r.method == 'GET' && p == '/api/v1/status') {
      final counts = <String, int>{};
      for (final m in byKey.values) {
        counts['${m['status']}'] = (counts['${m['status']}'] ?? 0) + 1;
      }
      return _json(200, {
        'server': {'name': 'MILANO Connect Gateway', 'version': '0.0-mock', 'time': DateTime.now().toUtc().toIso8601String()},
        'whatsapp': {'state': waState},
        'sending': {'paused': paused},
        'queue': counts,
        'capabilities': capabilities,
        'sync': {'maxStalenessMinutes': maxStalenessMinutes},
      });
    }
    if (r.method == 'POST' && p == '/api/v1/messages') {
      if (paused) return _err(423, 'paused');
      if (waState != 'connected') return _err(503, 'wa');
      final body = jsonDecode(r.body) as Map;
      final out = [];
      for (final m in (body['messages'] as List).cast<Map>()) {
        final k = '${m['idempotencyKey']}';
        final existing = byKey[k];
        if (existing != null) {
          if (existing['text'] != m['text'] || existing['dryRun'] != m['dryRun']) {
            return _err(409, 'idempotency_conflict');
          }
          out.add({'idempotencyKey': k, 'id': existing['id'], 'result': 'duplicate', 'status': existing['status']});
          continue;
        }
        final id = 'msg_${++_seq}';
        byKey[k] = {...Map<String, dynamic>.from(m), 'id': id, 'status': 'queued'};
        out.add({'idempotencyKey': k, 'id': id, 'result': 'created', 'status': 'queued'});
      }
      return _json(200, {'results': out});
    }
    if (r.method == 'GET' && p == '/api/v1/messages') {
      final st = r.url.queryParameters['status'];
      final sub = r.url.queryParameters['subscriberId'];
      final items = [
        for (final m in byKey.values)
          if ((st == null || m['status'] == st) && (sub == null || m['subscriberId'] == sub))
            {for (final e in m.entries) if (e.key != 'text' && e.key != 'phone') e.key: e.value}
      ];
      return _json(200, {'items': items, 'nextCursor': null});
    }
    final cancelRe = RegExp(r'^/api/v1/messages/([^/]+)/cancel$').firstMatch(p);
    if (r.method == 'POST' && cancelRe != null) {
      final m = byKey.values.where((m) => m['id'] == cancelRe.group(1)).firstOrNull;
      if (m == null) return _err(404, 'not_found');
      if (m['status'] != 'queued' && m['status'] != 'scheduled') return _err(409, 'not_cancellable');
      m['status'] = 'cancelled';
      return _json(200, {});
    }
    final retryRe = RegExp(r'^/api/v1/messages/([^/]+)/retry$').firstMatch(p);
    if (r.method == 'POST' && retryRe != null) {
      if (!capabilities.contains('retry')) return _err(404, 'not_found');
      final m = byKey.values.where((m) => m['id'] == retryRe.group(1)).firstOrNull;
      if (m == null) return _err(404, 'not_found');
      if (m['status'] != 'failed') return _err(409, 'not_retryable');
      m['status'] = 'queued';
      m['attempt'] = ((m['attempt'] as int?) ?? 1) + 1;
      return _json(200, {'id': m['id'], 'status': 'queued'});
    }
    if (r.method == 'POST' && p == '/api/v1/messages/cancel-by') {
      final b = jsonDecode(r.body) as Map;
      if (!cancelRequests.add('${b['requestId']}')) {
        return _json(200, {'cancelled': 0, 'result': 'duplicate'});
      }
      var n = 0;
      for (final m in byKey.values) {
        if (m['subscriberId'] == b['subscriberId'] &&
            (b['eventTypes'] as List).contains(m['eventType']) &&
            (m['status'] == 'queued' || m['status'] == 'scheduled' || m['status'] == 'held')) {
          m['status'] = 'cancelled';
          n++;
        }
      }
      return _json(200, {'cancelled': n});
    }
    if (r.method == 'POST' && p == '/api/v1/sync/subscribers') {
      final b = jsonDecode(r.body) as Map;
      final accepted = [], conflicts = [];
      for (final c in (b['changes'] as List).cast<Map>()) {
        final id = '${c['subscriberId']}';
        final cur = (subscribers[id]?['revision'] as int?) ?? 0;
        if ((c['revision'] as int) <= cur) {
          conflicts.add({
            'subscriberId': id,
            'serverRevision': cur,
            'serverSourceUpdatedAt': subscribers[id]?['sourceUpdatedAt'],
            'reason': 'stale_revision'
          });
          continue;
        }
        subscribers[id] = Map<String, dynamic>.from(c);
        accepted.add({'subscriberId': id, 'revision': c['revision']});
      }
      return _json(200, {'accepted': accepted, 'conflicts': conflicts, 'watermark': 'w${subscribers.length}'});
    }
    final docRe = RegExp(r'^/api/v1/sync/(rules|templates)$').firstMatch(p);
    if (r.method == 'PUT' && docRe != null) {
      final b = jsonDecode(r.body) as Map;
      final cur = docVersions[docRe.group(1)!] ?? 0;
      if (b['baseVersion'] != cur) return _err(409, 'version_conflict');
      docVersions[docRe.group(1)!] = cur + 1;
      return _json(200, {'version': cur + 1});
    }
    if (r.method == 'POST' && p == '/api/v1/control/pause') {
      paused = true;
      return _json(200, {});
    }
    if (r.method == 'POST' && p == '/api/v1/control/resume') {
      paused = false;
      return _json(200, {});
    }
    return _err(404, 'not_found');
  }

  /// محاكاة عامل الإرسال بالسيرفر: يرسل المنتظر غير المنتهي الصلاحية.
  void deliverPending(DateTime now) {
    if (paused || waState != 'connected') return;
    for (final m in byKey.values) {
      if (m['status'] != 'queued') continue;
      if (now.isAfter(DateTime.parse('${m['expiresAt']}'))) {
        m['status'] = 'cancelled';
        continue;
      }
      if (m['validationRequired'] != false) {
        final sub = subscribers['${m['subscriberId']}'];
        final upd = sub == null ? null : DateTime.parse('${sub['sourceUpdatedAt']}');
        final data = (sub?['data'] as Map?) ?? const {};
        final maxAge = (m['maxDataAgeMinutes'] as int?) ?? maxStalenessMinutes;
        final portalAt = DateTime.tryParse('${data['portalDataAsOf']}');
        final consentMap = data['consent'] is Map ? data['consent'] as Map : const {};
        final consent = '${consentMap['status'] ?? 'unknown'}';
        final consentTypes = (consentMap['types'] as List?)?.map((e) => '$e').toSet() ?? <String>{};
        final reason = sub == null
            ? 'no_subscriber_data'
            : sub['revision'] != m['subscriberRevision']
                ? 'subscriber_changed'
                : now.difference(upd!).inMinutes > maxAge ||
                        now.difference(upd).inMinutes > maxStalenessMinutes
                    ? 'stale_data'
                    : m['requiresPortalData'] == true &&
                            (portalAt == null || now.difference(portalAt).inMinutes > maxAge)
                        ? 'stale_portal_data'
                        : data['messagingStopped'] == true
                            ? 'messaging_stopped'
                            : consent == 'denied'
                                ? 'consent_denied'
                                : consent != 'granted' || !consentTypes.contains('${m['eventType']}')
                                    ? 'consent_required'
                                    : '${data['phone']}' != '${m['phone']}'
                                        ? 'phone_mismatch'
                                        : null;
        if (reason != null) {
          m['status'] = 'held';
          m['holdReason'] = reason;
          continue;
        }
      }
      if (m['dryRun'] == true) {
        m['status'] = 'simulated';
        continue;
      }
      sentLog.add('${m['idempotencyKey']}');
      m['status'] = 'sent';
    }
  }
}

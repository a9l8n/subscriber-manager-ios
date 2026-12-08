import 'dart:convert';

import 'package:sqflite/sqflite.dart';

import 'secret_scrubber.dart';

/// نسخة مختلفة من ملف الواتساب القديم على نفس القاعدة.
class MilanoImportConflict implements Exception {
  final String existing;
  final String incoming;
  const MilanoImportConflict(this.existing, this.incoming);
  @override
  String toString() => 'MilanoImportConflict($existing != $incoming)';
}

/// ترحيل `milano_connect.json` القديم إلى جداول `wa_*`.
///
/// - يعمل داخل معاملة المستدعي (ذرّي مع علامة الاستيراد).
/// - نفس البصمة = لا شيء؛ بصمة مختلفة = رفض (لا دمج صامت).
/// - الحمولات تُنقّى من الأسرار قبل التخزين.
class MilanoJsonImporter {
  const MilanoJsonImporter();

  static const String _markerKey = 'legacy_milano_import';

  Future<void> import(
    DatabaseExecutor db,
    Map<String, dynamic> json, {
    required String fingerprint,
    DateTime? now,
  }) async {
    final marker = await db.query('wa_state',
        where: 'key = ?', whereArgs: [_markerKey], limit: 1);
    if (marker.isNotEmpty) {
      final value = jsonDecode('${marker.first['value_json']}');
      final existing = value is Map ? '${value['fingerprint']}' : '';
      if (existing == fingerprint) return;
      throw MilanoImportConflict(existing, fingerprint);
    }
    final stamp = (now ?? DateTime.now()).toUtc().toIso8601String();

    Future<void> putState(String key, Object? value) => db.insert(
          'wa_state',
          {
            'key': key,
            'value_json': jsonEncode(SecretScrubber.scrub(value)),
            'updated_at': stamp,
          },
          conflictAlgorithm: ConflictAlgorithm.replace,
        );

    Future<void> replace(String table, Map<String, Object?> values) =>
        db.insert(table, values, conflictAlgorithm: ConflictAlgorithm.replace);

    // السيرفرات
    final servers = json['servers'];
    if (servers is List) {
      for (final raw in servers) {
        if (raw is! Map) continue;
        final s = Map<String, dynamic>.from(raw);
        final id = '${s['id'] ?? ''}'.trim();
        if (id.isEmpty) continue;
        await replace('wa_servers', {
          'id': id,
          'name': s['name']?.toString(),
          'url': s['url']?.toString(),
          'alt_url': s['altUrl']?.toString(),
          'role': s['role']?.toString(),
          'last_good': s['lastGood']?.toString(),
        });
      }
    } else if ('${json['serverUrl'] ?? ''}'.trim().isNotEmpty) {
      await replace('wa_servers', {
        'id': 'main',
        'name': 'الحاسبة الرئيسية',
        'url': '${json['serverUrl']}',
        'role': 'primary',
      });
    }

    final rules = json['rules'];
    if (rules is Map) {
      for (final entry in rules.entries) {
        await replace('wa_rules', {
          'event_type': '${entry.key}',
          'config_json': jsonEncode(SecretScrubber.scrub(entry.value)),
          'updated_at': stamp,
        });
      }
    }

    final active = json['activeTemplate'];
    if (active is Map) {
      for (final entry in active.entries) {
        await replace('wa_active_templates', {
          'event_type': '${entry.key}',
          'variant_id': '${entry.value}',
        });
      }
    }

    final variants = json['variants'];
    if (variants is Map) {
      for (final entry in variants.entries) {
        final list = entry.value;
        if (list is! List) continue;
        for (final raw in list) {
          if (raw is! Map) continue;
          final v = Map<String, dynamic>.from(raw);
          final id = '${v['id'] ?? ''}'.trim();
          if (id.isEmpty) continue;
          await replace('wa_templates', {
            'event_type': '${entry.key}',
            'variant_id': id,
            'name': v['name']?.toString(),
            'text': '${v['text'] ?? ''}',
          });
        }
      }
    }

    final consents = json['consents'];
    if (consents is Map) {
      for (final entry in consents.entries) {
        final value = entry.value;
        final c = value is Map ? Map<String, dynamic>.from(value) : const {};
        // حالات التطبيق القديم granted/denied تُترجم لحالات السيرفر، وأنواع
        // الموافقة تُحفظ كما هي حتى لا تتسع الموافقة عند الترحيل.
        final status = '${c['status'] ?? value ?? 'unknown'}';
        final types = c['types'];
        await replace('wa_consents', {
          'subscriber_id': '${entry.key}',
          'status': switch (status) {
            'granted' => 'optedIn',
            'denied' => 'optedOut',
            _ => status,
          },
          'at': c['at']?.toString(),
          'source': c['source']?.toString() ?? 'legacy',
          'types_json': types is List
              ? jsonEncode([for (final t in types) '$t'])
              : (status == 'granted' ? '[]' : null),
        });
      }
    }

    final consentHistory = json['consentHistory'];
    if (consentHistory is Map) {
      for (final entry in consentHistory.entries) {
        final list = entry.value;
        if (list is! List) continue;
        for (final raw in list) {
          final h = raw is Map ? Map<String, dynamic>.from(raw) : <String, dynamic>{};
          await db.insert('wa_consent_history', {
            'subscriber_id': '${entry.key}',
            'status': h['status']?.toString(),
            'at': h['at']?.toString(),
            'raw_json': jsonEncode(SecretScrubber.scrub(raw)),
          });
        }
      }
    }

    final stopped = json['stopped'];
    if (stopped is List) {
      for (final raw in stopped) {
        await replace('wa_stopped', {'subscriber_id': '$raw'});
      }
    }

    final handled = json['handled'];
    if (handled is Map) {
      for (final entry in handled.entries) {
        await replace('wa_handled_events', {
          'event_id': '${entry.key}',
          'handled_at': '${entry.value}',
        });
      }
    }

    final comm = json['comm'];
    if (comm is Map) {
      for (final entry in comm.entries) {
        final list = entry.value;
        if (list is! List) continue;
        for (final raw in list) {
          final c = raw is Map ? Map<String, dynamic>.from(raw) : <String, dynamic>{};
          await db.insert('wa_comm_log', {
            'subscriber_id': '${entry.key}',
            'event_type': c['eventType']?.toString(),
            'status': c['status']?.toString(),
            'at': '${c['at'] ?? stamp}',
            'raw_json': jsonEncode(SecretScrubber.scrub(raw)),
          });
        }
      }
    }

    final outbox = json['outbox'];
    if (outbox is List) {
      var index = 0;
      for (final raw in outbox) {
        final o = raw is Map ? Map<String, dynamic>.from(raw) : <String, dynamic>{};
        final opId = '${o['id'] ?? o['opId'] ?? o['op_id'] ?? 'legacy-outbox-$index'}';
        await replace('wa_outbox', {
          'op_id': opId,
          'kind': '${o['kind'] ?? 'enqueue'}',
          'payload_json': jsonEncode(SecretScrubber.scrub(raw)),
          'rejected': o['rejected'] == true ? 1 : 0,
          'created_at': '${o['createdAt'] ?? stamp}',
          'updated_at': stamp,
        });
        index++;
      }
    }

    final revisions = json['revisions'];
    if (revisions is Map) {
      for (final entry in revisions.entries) {
        final r = entry.value is Map
            ? Map<String, dynamic>.from(entry.value as Map)
            : const {};
        await replace('wa_revisions', {
          'subscriber_id': '${entry.key}',
          'rev': ((r['rev'] as num?) ?? 0).toInt(),
          'fp': r['fp']?.toString(),
          'at': r['at']?.toString(),
          'expires': r['exp']?.toString(),
          'debt': (r['debt'] as num?)?.toDouble(),
        });
      }
    }

    final review = json['opReview'];
    if (review is List) {
      for (final raw in review) {
        await db.insert('wa_op_review', {
          'raw_json': jsonEncode(SecretScrubber.scrub(raw)),
          'status': raw is Map ? raw['status']?.toString() : null,
        });
      }
    }

    await putState('quiet_hours', {
      'enabled': json['quietEnabled'] != false,
      'start': ((json['quietStart'] as num?) ?? 1320).toInt(),
      'end': ((json['quietEnd'] as num?) ?? 540).toInt(),
    });
    await putState('send_mode', '${json['sendMode'] ?? 'manual'}');
    await putState('emergency_stop', {
      'active': json['emergencyStop'] == true,
      if (json['emergencyAt'] != null) 'at': '${json['emergencyAt']}',
    });
    if (json['reminderWatch'] is Map) {
      await putState('reminder_watch', json['reminderWatch']);
    }
    await putState(_markerKey, {'fingerprint': fingerprint, 'at': stamp});
  }
}

import 'dart:convert';

import 'package:sqflite/sqflite.dart';

import '../ont/ont_service.dart';

class NetworkImportStats {
  const NetworkImportStats(
      {required this.fats, required this.assignments, required this.skipped});
  final int fats;
  final int assignments;
  final int skipped;
}

class SignalImportConflict implements Exception {
  final String existing;
  final String incoming;
  const SignalImportConflict(this.existing, this.incoming);
  @override
  String toString() => 'SignalImportConflict($existing != $incoming)';
}

class SignalImportStats {
  const SignalImportStats(
      {required this.readings,
      required this.latest,
      required this.archived,
      required this.alreadyImported});
  final int readings;
  final int latest;
  final int archived;
  final bool alreadyImported;
}

/// ترحيل كاش FAT/FDT من `settings` إلى جداول الشبكة، وكاش الإشارة الضوئية
/// من `settings['signalCache']` إلى جداول ONT.
///
/// - FAT/FDT: لا يكتب فوق تعيين له إصدار > 0 (حماية الأحدث)، والتكرار لا يضاعف.
/// - signalCache: استيراد لمرة واحدة ببصمة؛ نفس البصمة = لا شيء، مختلفة = رفض.
///   القيم غير الصالحة (≤ -40 أو null) تُحفظ كتاريخ غير صالح بلا قيمة ضوئية.
///   مفتاح `signalCache` القديم يبقى في الإعدادات دون حذف (لا فقدان).
class NonFinancialCacheImporter {
  const NonFinancialCacheImporter();

  static const String _signalMarker = 'legacy_signal_import';

  static Map<String, dynamic> _map(Object? value) =>
      value is Map ? Map<String, dynamic>.from(value) : <String, dynamic>{};

  Future<NetworkImportStats> importNetworkCaches(
    DatabaseExecutor db,
    Map<String, dynamic> settings, {
    DateTime? now,
  }) async {
    final fatCache = _map(settings['ftthFatCache']);
    final zoneCache = _map(settings['ftthZoneCache']);
    final stamp = (now ?? DateTime.now()).toUtc().toIso8601String();
    final fats = <String, String?>{};
    var assignments = 0;
    var skipped = 0;

    for (final entry in fatCache.entries) {
      final subscriber = '${entry.key}'.trim();
      final fat = '${entry.value}'.trim();
      if (subscriber.isEmpty || fat.isEmpty) continue;
      final zoneRaw = '${zoneCache[subscriber] ?? ''}'.trim();
      final zone = zoneRaw.isEmpty ? null : zoneRaw;
      fats.putIfAbsent(fat, () => zone);

      final existing = await db.query('subscriber_network',
          where: 'subscriber_id = ?', whereArgs: [subscriber], limit: 1);
      if (existing.isEmpty) {
        await db.insert('subscriber_network', {
          'subscriber_id': subscriber,
          'fat_id': fat,
          'zone': zone,
          'revision': 0,
          'updated_at': stamp,
        });
        assignments++;
      } else if ((((existing.first['revision'] as num?) ?? 0).toInt()) == 0) {
        await db.update(
          'subscriber_network',
          {'fat_id': fat, 'zone': zone, 'updated_at': stamp},
          where: 'subscriber_id = ? AND revision = 0',
          whereArgs: [subscriber],
        );
        assignments++;
      } else {
        skipped++; // تعيين أحدث لا يُكتب فوقه
      }
    }
    for (final entry in fats.entries) {
      await db.insert(
        'network_fats',
        {
          'fat_id': entry.key,
          'zone': entry.value,
          'raw_json': '{}',
          'updated_at': stamp,
        },
        conflictAlgorithm: ConflictAlgorithm.ignore,
      );
    }
    return NetworkImportStats(
        fats: fats.length, assignments: assignments, skipped: skipped);
  }

  Future<SignalImportStats> importSignalCache(
    DatabaseExecutor db,
    Object? signalCache, {
    required String fingerprint,
    DateTime? now,
  }) async {
    final marker = await db.query('db_meta',
        where: 'key = ?', whereArgs: [_signalMarker], limit: 1);
    if (marker.isNotEmpty) {
      final existing = '${marker.first['value']}';
      if (existing == fingerprint) {
        return const SignalImportStats(
            readings: 0, latest: 0, archived: 0, alreadyImported: true);
      }
      throw SignalImportConflict(existing, fingerprint);
    }
    final cache = _map(signalCache);
    var readings = 0;
    var latest = 0;
    var archived = 0;

    for (final entry in cache.entries) {
      if (entry.key == '__archive') continue;
      final username = '${entry.key}';
      final r = _map(entry.value);
      final sid = '${r['sid'] ?? ''}'.trim();
      final deviceKey = '${r['dk'] ?? ''}'.trim();
      final status = '${r['st'] ?? ''}';
      final at = '${r['at'] ?? ''}';

      final points = <({double? rx, String at})>[];
      final history = r['h'];
      if (history is List) {
        for (final point in history) {
          if (point is List && point.length == 2 && point[1] is num) {
            points.add((
              rx: point[0] is num ? (point[0] as num).toDouble() : null,
              at: DateTime.fromMillisecondsSinceEpoch((point[1] as num).toInt())
                  .toUtc()
                  .toIso8601String(),
            ));
          }
        }
      }
      if (r['rx'] is num && at.isNotEmpty && points.isEmpty) {
        points.add((rx: (r['rx'] as num).toDouble(), at: at));
      }

      double? lastValid;
      String? lastValidAt;
      for (final point in points) {
        final validity = OntService.validityOf(point.rx);
        await db.insert('ont_readings', {
          'subscriber_id': sid.isEmpty ? null : sid,
          'username': username,
          'device_key': deviceKey.isEmpty ? null : deviceKey,
          'status': status,
          // القيمة الخام تُحفظ (حتى -40)؛ المشبوه لا يُحوَّل لصفر ولا يُعتمد قياساً.
          'rx_power': validity == OntReadingValidity.invalid ? null : point.rx,
          'read_at': point.at,
          'source': 'signalCache',
          'valid': validity == OntReadingValidity.valid ||
                  validity == OntReadingValidity.weak
              ? 1
              : 0,
          'invalid_reason': switch (validity) {
            OntReadingValidity.invalid when point.rx == null => 'unavailable',
            OntReadingValidity.invalid => 'invalid_optical_value',
            OntReadingValidity.suspect => 'suspect_sentinel',
            _ => null,
          },
        });
        readings++;
        if ((validity == OntReadingValidity.valid ||
                validity == OntReadingValidity.weak) &&
            (lastValidAt == null || point.at.compareTo(lastValidAt) >= 0)) {
          lastValid = point.rx;
          lastValidAt = point.at;
        }
      }

      if (sid.isNotEmpty && lastValidAt != null) {
        final current = await db.query('ont_latest',
            where: 'subscriber_id = ?', whereArgs: [sid], limit: 1);
        final currentAt =
            current.isEmpty ? null : DateTime.tryParse('${current.first['read_at'] ?? ''}');
        if (currentAt == null ||
            !DateTime.parse(lastValidAt).isBefore(currentAt.toUtc())) {
          await db.insert(
            'ont_latest',
            {
              'subscriber_id': sid,
              'username': username,
              'device_key': deviceKey.isEmpty ? null : deviceKey,
              'status': status,
              'rx_power': lastValid,
              'read_at': lastValidAt,
            },
            conflictAlgorithm: ConflictAlgorithm.replace,
          );
          latest++;
        }
      }
    }

    final archive = cache['__archive'];
    if (archive is Map) {
      for (final entry in archive.entries) {
        final list = entry.value;
        if (list is! List) continue;
        for (final device in list) {
          final d = _map(device);
          await db.insert('ont_archived_devices', {
            'subscriber_id': null,
            'device_key': d['dk']?.toString(),
            'history_json': jsonEncode(d['h'] ?? const []),
            'ended_at': '${d['e'] ?? ''}',
          });
          archived++;
        }
      }
    }

    await db.insert('db_meta', {
      'key': _signalMarker,
      'value': fingerprint,
    });
    return SignalImportStats(
      readings: readings,
      latest: latest,
      archived: archived,
      alreadyImported: false,
    );
  }
}

import 'dart:convert';

import 'package:sqflite/sqflite.dart';

import '../../core/optical_signal.dart';
import '../db/unit_of_work.dart';
import '../models/ont_rows.dart';

/// صلاحية القراءة الضوئية:
/// - `invalid`: غير متاحة أو خارج النطاق الفيزيائي المعقول (بما فيها ≤ -40).
///   لا نعتبر -40 dBm قياساً صالحاً بلا دليل.
/// - `weak`: قراءة حقيقية لكن ضعيفة/سيئة حسب عتبات `OpticalSignal`.
/// - `valid`: قراءة حقيقية ضمن المدى.
enum OntReadingValidity { valid, weak, invalid }

class OntReadingOutcome {
  const OntReadingOutcome({
    required this.validity,
    required this.level,
    required this.storedAsLatest,
    required this.stale,
    this.reason,
  });
  final OntReadingValidity validity;
  final OpticalLevel level;
  final bool storedAsLatest;
  final bool stale;
  final String? reason;
}

/// تحديثات ONT ذرّية: تاريخ القراءات، آخر قراءة صالحة، تبديل الجهاز، ومنع القديم.
class OntService {
  OntService({required this.db});

  final Database db;

  /// الحد الأدنى الفيزيائي المعقول. ما دونه (وما يشمله -40) غير صالح.
  static const double minPlausibleDbm = -40;

  static OntReadingValidity validityOf(double? rx) {
    if (rx == null || rx.isNaN || rx.isInfinite) {
      return OntReadingValidity.invalid;
    }
    if (rx >= 0 || rx <= minPlausibleDbm) return OntReadingValidity.invalid;
    final level = OpticalSignal.classify(rx);
    if (level == OpticalLevel.weak || level == OpticalLevel.bad) {
      return OntReadingValidity.weak;
    }
    return OntReadingValidity.valid;
  }

  Future<OntReadingOutcome> recordReading({
    required String subscriberId,
    required String username,
    required String deviceKey,
    required String status,
    required double? rxPower,
    required DateTime readAt,
    required String source,
  }) async {
    late OntReadingOutcome outcome;
    await UnitOfWork(db).run((txn) async {
      final validity = validityOf(rxPower);
      final level = OpticalSignal.classify(rxPower);
      final reason = switch (validity) {
        OntReadingValidity.invalid when rxPower == null => 'unavailable',
        OntReadingValidity.invalid => 'invalid_optical_value',
        _ => null,
      };
      final at = readAt.toUtc();
      final atText = at.toIso8601String();

      await txn.insert('ont_readings', {
        'subscriber_id': subscriberId,
        'username': username,
        'device_key': deviceKey,
        'status': status,
        'rx_power': validity == OntReadingValidity.invalid ? null : rxPower,
        'read_at': atText,
        'source': source,
        'valid': validity == OntReadingValidity.invalid ? 0 : 1,
        'invalid_reason': reason,
      });

      final latestRows = await txn.query('ont_latest',
          where: 'subscriber_id = ?', whereArgs: [subscriberId], limit: 1);
      var stale = false;
      var storedAsLatest = false;

      if (latestRows.isNotEmpty) {
        final latest = latestRows.first;
        final latestAt = DateTime.tryParse('${latest['read_at'] ?? ''}');
        if (latestAt != null && at.isBefore(latestAt.toUtc())) {
          stale = true; // يُحفظ بالتاريخ فقط، ولا يستبدل الأحدث
        } else {
          final oldDevice = '${latest['device_key'] ?? ''}';
          if (deviceKey.isNotEmpty &&
              oldDevice.isNotEmpty &&
              deviceKey != oldDevice) {
            final history = await txn.query(
              'ont_readings',
              where: 'subscriber_id = ? AND device_key = ?',
              whereArgs: [subscriberId, oldDevice],
              orderBy: 'read_at ASC, id ASC',
            );
            await txn.insert('ont_archived_devices', {
              'subscriber_id': subscriberId,
              'device_key': oldDevice,
              'history_json': jsonEncode([
                for (final row in history)
                  {
                    'rx': row['rx_power'],
                    'at': row['read_at'],
                    'valid': row['valid'],
                  }
              ]),
              'ended_at': atText,
            });
            await txn.delete('ont_latest',
                where: 'subscriber_id = ?', whereArgs: [subscriberId]);
          }
        }
      }

      if (!stale && validity != OntReadingValidity.invalid) {
        await txn.insert(
          'ont_latest',
          {
            'subscriber_id': subscriberId,
            'username': username,
            'device_key': deviceKey,
            'status': status,
            'rx_power': rxPower,
            'read_at': atText,
          },
          conflictAlgorithm: ConflictAlgorithm.replace,
        );
        storedAsLatest = true;
      }

      await txn.insert(
        'ont_tried',
        {'username': username, 'tried_at': atText},
        conflictAlgorithm: ConflictAlgorithm.replace,
      );

      outcome = OntReadingOutcome(
        validity: validity,
        level: level,
        storedAsLatest: storedAsLatest,
        stale: stale,
        reason: reason,
      );
    });
    return outcome;
  }

  Future<OntLatestRow?> latestFor(String subscriberId) async {
    final rows = await db.query('ont_latest',
        where: 'subscriber_id = ?', whereArgs: [subscriberId], limit: 1);
    return rows.isEmpty ? null : OntLatestRow(rows.first);
  }

  Future<List<OntReadingRow>> history(String subscriberId, {int limit = 100}) async =>
      (await db.query('ont_readings',
              where: 'subscriber_id = ?',
              whereArgs: [subscriberId],
              orderBy: 'read_at DESC, id DESC',
              limit: limit))
          .map(OntReadingRow.new)
          .toList();

  Future<List<OntArchivedDeviceRow>> archivedDevices(String subscriberId) async =>
      (await db.query('ont_archived_devices',
              where: 'subscriber_id = ?',
              whereArgs: [subscriberId],
              orderBy: 'ended_at ASC, id ASC'))
          .map(OntArchivedDeviceRow.new)
          .toList();
}

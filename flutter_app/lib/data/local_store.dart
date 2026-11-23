import 'dart:convert';
import 'dart:io' show Directory, Platform;

import 'package:flutter/foundation.dart';
import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

/// Offline-first storage. Only business data is backed up; credentials never are.
class LocalStore {
  LocalStore._();
  static final LocalStore instance = LocalStore._();

  static const _dbName = 'agent_portal_manager.db';
  static const _webKey = 'agentPortalManagerStateV1';
  static const _rowKey = 'app';
  Database? _db;
  bool _ready = false;

  Future<void> open() async {
    if (_ready) return;
    if (kIsWeb) {
      _ready = true;
      return;
    }
    if (!Platform.isAndroid && !Platform.isIOS) {
      sqfliteFfiInit();
      databaseFactory = databaseFactoryFfi;
    }
    final Directory base = Platform.isAndroid || Platform.isIOS
        ? await getDatabasesPath().then((path) => Directory(path))
        : await getApplicationSupportDirectory();
    await base.create(recursive: true);
    _db = await openDatabase(
      p.join(base.path, _dbName),
      version: 1,
      onCreate: (db, version) async {
        await db.execute(
          'CREATE TABLE app_state (id TEXT PRIMARY KEY, json TEXT NOT NULL, updated_at TEXT NOT NULL)',
        );
      },
    );
    _ready = true;
  }

  Future<Map<String, dynamic>> read() async {
    await open();
    String? json;
    if (kIsWeb) {
      json = (await SharedPreferences.getInstance()).getString(_webKey);
    } else {
      final rows = await _db!.query(
        'app_state',
        where: 'id = ?',
        whereArgs: [_rowKey],
        limit: 1,
      );
      if (rows.isNotEmpty) json = rows.first['json'] as String?;
    }
    if (json == null || json.isEmpty) return emptyState();
    try {
      final decoded = jsonDecode(json);
      if (decoded is! Map) return emptyState();
      return normalizeState(Map<String, dynamic>.from(decoded));
    } catch (_) {
      return emptyState();
    }
  }

  Future<void> write(Map<String, dynamic> state) async {
    await open();
    final normalized = normalizeState(state);
    final json = jsonEncode(normalized);
    if (kIsWeb) {
      await (await SharedPreferences.getInstance()).setString(_webKey, json);
      return;
    }
    await _db!.insert('app_state', {
      'id': _rowKey,
      'json': json,
      'updated_at': DateTime.now().toUtc().toIso8601String(),
    }, conflictAlgorithm: ConflictAlgorithm.replace);
  }

  Future<void> close() async {
    await _db?.close();
    _db = null;
    _ready = false;
  }

  static Map<String, dynamic> emptyState() => {
    'version': 1,
    'customers': <Map<String, dynamic>>[],
    'transactions': <Map<String, dynamic>>[],
    'closedPeriods': <Map<String, dynamic>>[],
    'settings': <String, dynamic>{
      'themeMode': 'light',
      'subscriptionPeriod': 'calendarMonth',
      'showDebtOnCards': true,
      'showDateTime': true,
      'showDebtReminderBadge': true,
      'officeName': '',
      'officePhone': '',
      'officeHours': '',
      'officeAddress': '',
      'agentName': '',
      'agentPhone': '',
      // Device metadata may be backed up; router credentials are stored only
      // in the platform's secure storage and are never included here.
      'networkDevices': <Map<String, dynamic>>[],
      'notificationsEnabled': false,
      'notifyExpiringSoon': true,
      'notifyDailyDebt': true,
      'notifyLowAgentBalance': true,
      'notifyDebtAdded': false,
      'notifyPayment': false,
      'notifyRenewal': false,
      'notificationLowBalanceThreshold': 250000,
      'portalWalletBalance': null,
      'portalWalletUpdatedAt': '',
      'whatsappTemplates': <Map<String, dynamic>>[],
      'messageTemplates': <String, dynamic>{},
      'prices': <String, dynamic>{},
    },
  };

  /// Accepts both this app's JSON and the existing Subscriber Manager v1 backup.
  static Map<String, dynamic> normalizeState(Map<String, dynamic> state) {
    final result = emptyState();
    result['customers'] = _mapList(state['customers']);
    result['transactions'] = _mapList(state['transactions']);
    result['closedPeriods'] = _mapList(state['closedPeriods']);
    if (state['settings'] is Map) {
      final sourceSettings = Map<String, dynamic>.from(
        state['settings'] as Map,
      );
      final normalizedSettings = {
        ...result['settings'] as Map<String, dynamic>,
        ...sourceSettings,
      };
      final templates = Map<String, dynamic>.from(
        normalizedSettings['messageTemplates'] is Map
            ? normalizedSettings['messageTemplates'] as Map
            : const <String, dynamic>{},
      );
      const legacyTemplateKeys = {
        'expiryReminder': 'expiryReminderText',
        'debtReminder': 'debtReminderText',
        'debtPayment': 'receiptRecordedReminderText',
        'debtAdded': 'debtRecordedReminderText',
        'subscriptionRenewal': 'activationReminderText',
      };
      for (final entry in legacyTemplateKeys.entries) {
        if (!templates.containsKey(entry.key)) {
          final oldText =
              sourceSettings[entry.value] ??
              (entry.key == 'debtPayment'
                  ? sourceSettings['paymentReminderText']
                  : null);
          if (oldText is String && oldText.trim().isNotEmpty) {
            templates[entry.key] = oldText;
          }
        }
      }
      normalizedSettings['messageTemplates'] = templates;
      if (normalizedSettings['officeHours'] == null) {
        final from = '${sourceSettings['officeOpenFrom'] ?? ''}'.trim();
        final to = '${sourceSettings['officeOpenTo'] ?? ''}'.trim();
        normalizedSettings['officeHours'] = from.isEmpty && to.isEmpty
            ? ''
            : '$from–$to';
      }
      result['settings'] = normalizedSettings;
    }
    return result;
  }

  static List<Map<String, dynamic>> _mapList(Object? value) {
    if (value is! List) return <Map<String, dynamic>>[];
    return value
        .whereType<Map>()
        .map((item) => Map<String, dynamic>.from(item))
        .toList();
  }
}

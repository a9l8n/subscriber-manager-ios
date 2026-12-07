// M7: حفظ الإعدادات غير المالية (الثيمات الست، اللغة، القوالب، التفضيلات)
// عبر الاستيراد القديم والإسقاط، واستبعاد الأسرار.
@Tags(['integration'])
library;

import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';
import 'package:wakeel_app/core/theme.dart';
import 'package:wakeel_app/data/adapters/legacy_state_projector.dart';
import 'package:wakeel_app/data/import/legacy_importer.dart';
import 'package:wakeel_app/data/import/legacy_source.dart';
import 'package:wakeel_app/data/import/legacy_field_policy.dart';
import 'package:wakeel_app/data/schema/field_ownership.dart';

import '../support/relational_env.dart';

Map<String, dynamic> _state() => {
      'version': 1,
      'customers': <Object>[],
      'transactions': <Object>[],
      'closedPeriods': <Object>[],
      'settings': {
        'themeName': 'sunset',
        'themeMode': 'dark',
        'themeAccent': 0xFFFF8A4C,
        'languageCode': 'ar',
        'subscriptionPeriod': 'calendarMonth',
        'messageTemplates': {'debtPayment': 'واصلنا {amount}'},
        'prices': {'Basic': 35000, 'Plus': 50000},
        'customPlans': ['مخصص 1', 'مخصص 2'],
        'hiddenPlans': ['قديم'],
        'homeLayout': {'order': ['a', 'b']},
        'homeActions': ['pay', 'renew'],
        'subscribersUi': {'density': 'compact'},
        'smartRules': {'weakDbm': -25},
        'smartGroups': [
          {'id': 'g1', 'name': 'مجموعة'}
        ],
        'notifTypes': {'sync': true, 'finance': false},
        'officeName': 'مكتب تجريبي',
        'officePhone': '0000000000',
        'bottomNavOrder': ['home', 'subs', 'fin', 'net'],
        'appBadge': false,
        'showDebtOnCards': false,
        'faceIdLock': true,
        'faceIdLockMinutes': 5,
        'ftthInAppRenewals': {'S1': '2026-01-01T00:00:00.000Z'},
        'ftthExpiresSnapshot': {'S1': '2026-02-01T00:00:00.000Z'},
        'portalPassword': 'SYNTHETIC-NOT-IMPORTED',
      },
    };

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  late RelationalEnv env;
  setUp(() async {
    env = RelationalEnv();
    await env.setUp();
  });
  tearDown(() => env.tearDown());

  Future<String> legacyDb() async {
    final path = '${env.dir.path}${Platform.pathSeparator}legacy.db';
    final db = await databaseFactory.openDatabase(path,
        options: OpenDatabaseOptions(singleInstance: false));
    await db.execute(
        'CREATE TABLE app_state (id TEXT PRIMARY KEY, json TEXT NOT NULL, updated_at TEXT NOT NULL)');
    await db.insert('app_state', {
      'id': 'app',
      'json': jsonEncode(_state()),
      'updated_at': 'now',
    });
    await db.close();
    return path;
  }

  test('الإعدادات غير المالية تُحفظ حرفياً', () async {
    final source = _state();
    final sourceSettings = Map<String, dynamic>.from(source['settings'] as Map);
    final path = await legacyDb();
    final report = await LegacyImporter(
            source: LegacySource(path), target: env.db)
        .run();
    expect(report.completed, isTrue);

    final projected = await env.read(const LegacyStateProjector().project);
    final settings = Map<String, dynamic>.from(projected['settings'] as Map);

    for (final entry in sourceSettings.entries) {
      if (LegacyFieldPolicy.nonImportableSettings.contains(entry.key)) continue;
      if (LegacyFieldPolicy.isSecretKey(entry.key)) continue;
      expect(jsonEncode(settings[entry.key]), jsonEncode(entry.value),
          reason: 'فُقد الإعداد ${entry.key}');
    }
    expect(settings.containsKey('portalPassword'), isFalse);
    expect(jsonEncode(await env.db.query('settings')),
        isNot(contains('SYNTHETIC-NOT-IMPORTED')));
  });

  test('الثيمات الست تُحفظ كقيم نصوص بلا تغيير', () async {
    expect(AppTheme.palettes.map((p) => p.id).toSet(), hasLength(6));
    for (final palette in AppTheme.palettes) {
      await env.db.insert(
        'settings',
        {
          'key': 'themeProbe.${palette.id}',
          'value_json': jsonEncode(palette.id),
          'updated_at': 'now',
        },
        conflictAlgorithm: ConflictAlgorithm.replace,
      );
    }
    await env.read((session) async {
      for (final palette in AppTheme.palettes) {
        final row = await session.first('settings',
            where: 'key = ?', whereArgs: ['themeProbe.${palette.id}']);
        expect(jsonDecode('${row!['value_json']}'), palette.id);
      }
    });
  });

  test('بيان الملكية يغطي المجالات غير المالية', () {
    expect(FieldOwnership.validate(), isEmpty);
    for (final entry in const [
      ('whatsapp', 'consentStatus'),
      ('whatsapp', 'outboxStatus'),
      ('ont', 'rxPower'),
      ('ont', 'validity'),
      ('notification', 'eventKey'),
      ('notification', 'state'),
      ('network', 'fatId'),
      ('network', 'revision'),
    ]) {
      expect(FieldOwnership.ownerOf(entry.$1, entry.$2), isNotNull,
          reason: '${entry.$1}.${entry.$2}');
    }
  });
}

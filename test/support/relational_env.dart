// بيئة اختبار قاعدة البيانات العلائقية (sqflite_common_ffi) على ويندوز/لينكس/ماك.
//
// تعتمد الوحدة التطويرية sqflite_common_ffi التي يضيفها quality gate مؤقتاً:
//   flutter pub add --dev sqflite_common_ffi
//   flutter test --tags integration test/integration/<file>
//   git checkout -- pubspec.yaml pubspec.lock && flutter pub get
import 'dart:io';

import 'package:sqflite_common_ffi/sqflite_ffi.dart';
import 'package:wakeel_app/data/access/read_session.dart';
import 'package:wakeel_app/data/db/database.dart';
import 'package:wakeel_app/data/db/migration_catalog.dart';
import 'package:wakeel_app/data/db/migration_runner.dart';

import 'relational_fixture_seeder.dart';

class RelationalEnv {
  static bool _ffiReady = false;

  late final Directory dir;
  late final String dbPath;
  WakeelDatabase? _db;

  Future<void> setUp() async {
    if (!_ffiReady) {
      sqfliteFfiInit();
      databaseFactory = databaseFactoryFfi;
      _ffiReady = true;
    }
    dir = await Directory.systemTemp.createTemp('wakeel_m2_');
    dbPath = '${dir.path}${Platform.pathSeparator}wakeel_data_v2.db';
    _db = await WakeelDatabase.open(path: dbPath);
    await MigrationRunner(db: _db!.db, migrations: kMigrations).run();
  }

  Database get db => _db!.db;

  Future<void> tearDown() async {
    try {
      await _db?.close();
    } catch (_) {}
    try {
      await dir.delete(recursive: true);
    } catch (_) {}
  }

  Future<void> seed(Map<String, dynamic> state) =>
      seedRelationalState(db, state);

  Future<T> read<T>(Future<T> Function(ReadSession session) action) =>
      ReadSession.run(db, action);

  Future<Database> openIndependent() => databaseFactory.openDatabase(
        dbPath,
        options: OpenDatabaseOptions(
          singleInstance: false,
          onConfigure: WakeelDatabase.configure,
        ),
      );
}

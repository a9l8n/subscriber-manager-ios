import 'package:flutter/widgets.dart';
import 'package:path_provider/path_provider.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

import 'main.dart' as app;

/// مدخل نسخة الويندوز: قاعدة البيانات عبر sqflite_common_ffi (يضيف سكربت البناء
/// الحزمتين sqflite_common_ffi و sqlite3_flutter_libs وقت البناء فقط).
Future<void> main() async {
  WidgetsFlutterBinding.ensureInitialized();
  sqfliteFfiInit();
  databaseFactory = databaseFactoryFfi;
  final dir = await getApplicationSupportDirectory();
  await databaseFactoryFfi.setDatabasesPath(dir.path);
  await app.main();
}

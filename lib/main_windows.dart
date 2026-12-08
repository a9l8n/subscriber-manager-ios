import 'package:path_provider/path_provider.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

import 'data/backup/startup_recovery.dart';
import 'data/db/database.dart';
import 'main.dart' as app;

/// مدخل نسخة الويندوز: قاعدة البيانات عبر sqflite_common_ffi (يضيف سكربت البناء
/// الحزمتين sqflite_common_ffi و sqlite3_flutter_libs وقت البناء فقط).
Future<void> main() async {
  sqfliteFfiInit();
  databaseFactory = databaseFactoryFfi;
  final dir = await getApplicationSupportDirectory();
  await databaseFactoryFfi.setDatabasesPath(dir.path);
  // بوابة الاسترداد قبل أي فتح عادي للقاعدة العلائقية: حالة غير مستقرة
  // (journal غير محسوم/سجل تالف) تُوقف البدء بدل فتح قاعدة مختلطة.
  final relationalPath = await WakeelDatabase.defaultPath();
  await DatabaseStartupRecovery.runIfNeeded(targetPath: relationalPath);
  await app.main();
}

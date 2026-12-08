// R07 Phase 3: توثيق قدرات المحرك الفعلية لتحميل صورة قاعدة من الذاكرة.
// هذا الاختبار حارس قدرات: نجاحه يعني أن المانع الموثّق ما زال قائماً.
@Tags(['integration'])
library;

import 'package:flutter_test/flutter_test.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUpAll(() {
    sqfliteFfiInit();
    databaseFactory = databaseFactoryFfi;
  });

  test('المحرك الحالي: لا MEMDB ولا DESERIALIZE ولا VFS ذاكرة معروف', () async {
    final db = await databaseFactory.openDatabase(
      inMemoryDatabasePath,
      options: OpenDatabaseOptions(singleInstance: false),
    );
    try {
      final cipher = await db.rawQuery('PRAGMA cipher_version');
      expect(cipher, isNotEmpty, reason: 'ليس SQLCipher');
      final options = (await db.rawQuery('PRAGMA compile_options'))
          .map((row) => '${row.values.first}')
          .toSet();
      final memoryImage = options
          .where((o) => o.contains('MEMDB') || o.contains('DESERIALIZE'))
          .toList();
      expect(memoryImage, isEmpty,
          reason: 'تغيّرت قدرات المحرك ($memoryImage): '
              'أعد تقييم تحميل الحمولة القديمة داخل الذاكرة بدل ملف نصي مؤقت');
      // خاصية أمان نعتمد عليها: القيمة الافتراضية للمحرك MEMORY، وتُثبَّت
      // صراحةً أيضاً على كل اتصال (PRAGMA temp_store = MEMORY).
      expect(options, contains('TEMP_STORE=2'));
    } finally {
      await db.close();
    }
  });
}

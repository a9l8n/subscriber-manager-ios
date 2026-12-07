// M1: تحقق محلي من حالة تشفير قاعدة البيانات أثناء الراحة.
//
// هذا الاختبار يثبّت الحقيقة الحالية ولا يدّعي تشفيراً:
// الحزمة الحالية sqflite/sqflite_common_ffi تستعمل SQLite عادياً، وليس SQLCipher.
// عند إضافة SQLCipher على أي منصة يجب أن يتغيّر هذا الاختبار consciously
// مع إثبات أن الملف لا يُفتح بلا مفتاح.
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

  test('SQLCipher غير مفعّل في الحزمة الحالية (لا ادعاء تشفير)', () async {
    final db = await databaseFactory.openDatabase(
      inMemoryDatabasePath,
      options: OpenDatabaseOptions(singleInstance: false),
    );
    addTearDown(db.close);
    final cipher = await db.rawQuery('PRAGMA cipher_version');
    // إن فشل هذا: تغيّرت البيئة وأصبح SQLCipher متاحاً → راجع خطة المفاتيح
    // والنسخ قبل أي اعتماد، ولا تعتمد التشفير تلقائياً.
    expect(cipher, isEmpty,
        reason: 'تغيّرت البيئة: SQLCipher متاح الآن — راجع تصميم المفاتيح أولاً');
    // PRAGMA key بلا SQLCipher يُتجاهل بصمت، لذلك لا يُستعمل كدليل.
    expect(await db.rawQuery('PRAGMA integrity_check'), [
      {'integrity_check': 'ok'}
    ]);
  });
}

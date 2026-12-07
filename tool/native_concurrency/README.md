# هارنسات التزامن الأصلية (Native Engine Concurrency)

## الحالة بصراحة

| النوع | الدليل | نُفِّذ هنا؟ |
|---|---|---|
| عزلتا Dart حقيقيتان (VM على Windows) | `test/integration/concurrency_scheduler_test.dart` — «كاتبان في عزلتين مستقلتين» | **نعم** |
| اتصالان مستقلان في نفس العزل | نفس الملف — «كاتبان في نفس العزل» | **نعم** |
| محركا Flutter أصليان — Android | هذا المستند | **لا** |
| محركا Flutter أصليان — iOS | هذا المستند | **لا** (لا toolchain iOS على ويندوز) |
| محركا Flutter أصليان — Windows | هذا المستند | **لا** (مجلد `windows/` غير موجود بقرار المالك) |

> **لا يُدّعى نجاح أي اختبار محرك أصلي.** التحقق الأصلي غير المنفَّذ **مانع إصدار إلزامي**،
> حتى لو نجحت كل اختبارات العزل.

## الفرق الجوهري

اختبار العزلتين يشغّل محركي تنفيذ Dart مستقلين داخل نفس العملية، وكل واحد يفتح اتصال SQLite
مستقلاً. هذا يختبر التعارض الحقيقي بين اتصالين ومعالجة `busy`، لكنه **ليس** محركي Flutter
(لا plugin registrants منفصلين، ولا دورة حياة تطبيق، ولا خلفية نظام). اختبار المحركين الأصليين
يغطي: تسجيل الإضافات مرتين، Secure Storage من محركين، دورة حياة الخلفية، وWAL عبر العمليات.

## البروتوكول المشترك

- مدخل المحرك الثاني: `engineWorkerMain` في `engine_worker.dart`.
- قناة `milano.test/concurrency`:
  - `readyForWork` ← `{dbPath, workerId, writes}`
  - `workerDone` → `{workerId, writes, ok}`
- الهارنس:
  1. ينشئ قاعدة الاختبار ويشغّل الترحيلات.
  2. يشغّل محركين مستقلين (أو عمليتين).
  3. يرسل لكل منهما نفس `dbPath` وعدداً من الكتابات بمعرّفات فريدة لكل عامل.
  4. ينتظر الاثنين، ثم يتحقق: عدد الصفوف = مجموع كتابات العاملين، بلا تكرار ولا فقدان،
     و`integrity_check=ok`.
  5. يعيد نفس التجربة مع كتابات متداخلة على نفس المشترك لإظهار رفض اللقطة القديمة.

## Android

- الآلية المقترحة: `FlutterEngineGroup` في Activity اختبار، محركان، `MethodChannel` لكل واحد،
  `DartEntrypoint(functionName: 'engineWorkerMain')`.
- المتطلبات: جهاز/محاكي متصل، `sqflite_common_ffi` غير مطلوب (sqflite الأصلي)، حزمة
  `integration_test` اختيارية.
- الأوامر:
  ```
  flutter devices
  flutter test integration_test/native_concurrency_android_test.dart -d <device>
  # أو: flutter drive --driver=test_driver/integration_test.dart \
  #     --target=integration_test/native_concurrency_android_test.dart -d <device>
  ```
- الحالة هنا: لم يُشغَّل (لا جهاز متصل؛ والهارنس نفسه يحتاج كتابة كود Kotlin/Dart وتضمينه).

## iOS

- الآلية: XCTest/UI test مع `FlutterEngineGroup` أو محرك رئيسي + `BGAppRefreshTask`،
  والمحرك الثاني عبر `engineWorkerMain`.
- المتطلبات: Mac + Xcode + جهاز حقيقي (محاكي لا يكفي لاختبار الخلفية).
- الأوامر (على macOS):
  ```
  flutter test integration_test/native_concurrency_ios_test.dart -d <iphone>
  ```
- الحالة هنا: غير متاح (ويندوز). يبقى مانع إصدار.

## Windows

- الآلية: runner C++ ينشئ `FlutterEngine` اثنين بنفس `dart_entrypoint_arguments`، ويشغّل
  `engineWorkerMain` في الثاني عبر `DartEntrypoint`، مع قناة لكل محرك.
- المتطلبات: منصة Windows الموجودة لدى المالك (لا يُعاد توليدها هنا) + VS 2022.
- الحالة هنا: مجلد `windows/` غير موجود، فغير متاح.

## شرط القبول

لا يُغلق هذا البند إلا بعد تشغيل هارنس أصلي واحد على الأقل على كل منصة مستهدفة، مع دليل خام
حفظ في `quality_reports/`، وتوثيق ما نُفِّذ فعلاً وما لم يُنفَّذ.

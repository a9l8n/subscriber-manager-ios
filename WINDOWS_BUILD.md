# بناء نسخة الويندوز من تطبيق «إدارة المشتركين» (Flutter)

## المطلوب (للمبرمج / ChatGPT)
هذا مشروع Flutter (Dart 3) لتطبيق RTL عربي. مجلد `windows/` غير موجود وسيتولد بالأمر أدناه.
الهدف: ملف تشغيل Windows (`wakeel_app.exe` مع مجلد Release كامل) يعمل بدون تثبيت.

## الأوامر (على ويندوز 10/11 مع Flutter stable + Visual Studio 2022 بحمل "Desktop development with C++")
```
flutter create --platforms=windows --org com.subscribermanager --project-name wakeel_app .
flutter pub add sqflite_common_ffi sqlite3_flutter_libs
flutter pub get
dart run flutter_launcher_icons -f tools_windows_icon.yaml
flutter build windows --release -t lib/main_windows.dart
```
الناتج: `build\windows\x64\runner\Release\` (انسخ المجلد كاملاً، لا الـ exe وحده).

## ملاحظات مهمة
- `lib/main_windows.dart` هو مدخل سطح المكتب: يفعّل `sqflite_common_ffi` لقاعدة البيانات ثم يشغّل `main()` العادي.
- حزمتا `sqflite_common_ffi` و `sqlite3_flutter_libs` تُضافان وقت بناء الويندوز فقط (عمداً حتى لا تتأثر بناءات الآيفون والأندرويد).
- غير مدعوم على الويندوز: تسجيل Google Drive للنسخ الاحتياطي (google_sign_in)، الإشعارات المحلية، بصمة الوجه (تتحول Windows Hello إن وُجدت). التطبيق يلتقط أخطاءها ولا يتعطل.
- شاشة تجديد اللوحة (WebView) غير متاحة؛ الكود يفتح `https://admin.ftth.iq` بالمتصفح على الويندوز.
- إن ظهرت أخطاء ترجمة بمكتبة معينة على الويندوز، الحل: استبدالها أو تغليف استخدامها بـ `if (Platform.isWindows)`.
- بُني مدخل السيرفر `lib/main_server.dart` وجُرِّب (2026-12-08، `docs/WINDOWS_SERVICE.md`). واجهة المكتب `lib/main_windows.dart` لم يُؤهَّل تشغيلها بعد.

## نص جاهز لإرساله لـ ChatGPT
> هذا مشروع Flutter مرفق كملف zip. أريد بناء نسخة Windows منه. اتبع ملف WINDOWS_BUILD.md،
> نفّذ الأوامر المذكورة، وأصلح أي أخطاء ترجمة تظهر تخص الويندوز دون تغيير سلوك التطبيق على iOS/Android،
> ثم أعطني مجلد Release جاهزاً (مضغوطاً zip) مع شرح تشغيله.

## وضع السيرفر بلا واجهة (CS8)

لبناء عملية السيرفر المركزي وحدها (بلا نافذة) استخدم نفس الخطوات أعلاه مع:
```
flutter build windows --release -t lib/main_server.dart
```
ثم شغّل الناتج بـ`--database <path> [--port 4848]`. الاستماع على loopback فقط،
وسيرفر واحد لكل قاعدة (قفل ملف حصري). التسجيل كخدمة Windows والبدء التلقائي
لم يُختبرا بعد: انظر `docs/WINDOWS_SERVICE.md`.

## Google Drive على الويندوز (نسخ احتياطي تلقائي)
- الكود جاهز: `lib/services/desktop_drive_auth.dart` + فرع الويندوز في `cloud_backup_service.dart`.
- يحتاج مرة واحدة: Google Cloud Console ← فعّل Google Drive API ← Credentials ← Create OAuth client ID ← نوع **Desktop app**.
- في التطبيق: الإعدادات ← «بيانات Google للويندوز» ← الصق Client ID و Client secret ← فعّل «نسخ تلقائي إلى Google Drive» ← يفتح المتصفح لتسجيل الدخول.
- بعدها يُرفع الباك اب تلقائياً بعد كل تغيير (بعد 3 ثوانٍ)، ويُجدَّد التفويض تلقائياً.

# V8 — حالة التسليم والموانع (2026-12-09)

الفرع `design-v8` (محلي، بلا دمج ولا push). هذه الوثيقة تسجّل ما يمكن بناؤه فعلاً وما يمنعه، بلا ادعاء.

## ما بُني فعلاً
| المخرَج | الحالة |
|---|---|
| Windows (تطبيق/سيرفر Flutter) | يُبنى على هذا الجهاز (Visual Studio Build Tools 2022 + SDK 10.0.26100) من نسخة معزولة؛ **غير موقّع Authenticode**، وهوية `Runner.rc` (CompanyName/ProductName) غير مثبّتة بعد (CS10-A) فلا يُعتمد للإنتاج قبلها |
| Android | يُبنى Release، لكن **توقيع الإنتاج ممنوع علينا**: `android/app/build.gradle.kts` يحيل إلى `wakeel-release.keystore` بكلمات مرور `REDACTED` والملف غير موجود (R17: سر يحمله المالك). لا نُنشئ مفتاحاً بديلاً لأنه يغيّر هوية التوقيع ويمنع تحديث النسخ المثبتة |
| iOS IPA موقّع | **مستحيل على Windows**: يتطلب macOS وXcode وشهادة/ملف تعريف Apple للحزمة `com.subscribermanager.app` (R17 + جهاز iPhone حقيقي) |

## ما يلزم من المالك
1. ملف `wakeel-release.keystore` وكلمتا المرور (خارج المستودع) لتوقيع APK/AAB: يوضع الملف في `android/app/` وتُدخل الكلمات محلياً دون حفظها.
2. شهادة Authenticode (اختيارية للتجربة، لازمة للتوزيع) وقيمتا `CompanyName/ProductName` النهائيتان.
3. جهاز macOS + حساب Apple Developer لبناء IPA وتوقيعه.

## موانع تقنية موثقة في V8
- `PollService` (Android): فرع `catch` يستدعي `stopSelf()` دون `startForeground()` فيُطلق `ForegroundServiceDidNotStartInTimeException` إن فشل الاستدعاء؛ و`startForeground` ينتظر خيط الواجهة. **لم يُعدَّل ولم يُختبر على جهاز حقيقي.**
- الثبات 240 دقيقة جرى على `02ff78f` (قبل V8) فلا يغطي تغييرات V8 على السيرفر.

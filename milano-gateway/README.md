# MILANO Connect Gateway 2.0.0 (Windows)

بوابة واتساب لتطبيق «إدارة المشتركين» (iOS 4.1.0+503) حسب عقد `docs/MILANO-Connect-API-Final.md`.

- `src/core` — قاعدة البيانات (SQLite المدمج)، المحرك (الطابور/التحقق/الإرسال/المزامنة)، REST API، الشبكة والتشخيص، السجل، النسخ الاحتياطي.
- `src/providers` — طبقة المزوّد: `wwebjs.js` (واتساب ويب)، `fake.js` (للاختبارات فقط). مزوّد WhatsApp Business API الرسمي يضاف بنفس الواجهة.
- `src/server` — عملية الخادم (Electron utilityProcess) وتشتغل أيضاً بـ Node للاختبارات.
- `src/main` — العملية الرئيسية: الواجهة، الأيقونة، المفاتيح بـ DPAPI، إعادة تشغيل الخادم، الفحص الذاتي.
- `src/ui` — الواجهة العربية (RTL).
- `build/installer.nsh`, `scripts/network-fix.ps1` — المثبّت وإعداد الشبكة بموافقة المستخدم.
- `test/` — بوابة الجودة (`npm test`)، `ci/windows-ci.ps1` — الاختبار على ويندوز حقيقي.

بناء: `npm install && npm test && npm run dist:win`

نسخة المصدر في هذا المجلد مبنية على `milano-gateway@6869aec` مع قفل التبعيات. للتثبيت استخدم `npm ci`.

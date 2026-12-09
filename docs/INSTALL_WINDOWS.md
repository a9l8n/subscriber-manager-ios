# تنصيب Windows (حاسبة المكتب)
1. شغّل `MILANO-ZEUS-Setup.exe` (سيطلب UAC؛ سيظهر تحذير SmartScreen لأن الملف غير موقّع: «مزيد من المعلومات ← تشغيل على أي حال»). انتظر حتى تظهر «Exit code: 0» ثم اضغط أي مفتاح.
2. **تنصيب صامت:** في نافذة مدير: `set MZE_SILENT=1` ثم تشغيل الملف؛ رمز الخروج = نتيجة التنصيب (0 نجاح، 3 الخدمة بدأت لكن health لم يجب، 4 فشل مع السبب في السجل). لا تمرّر مفاتيح (`/Q` وغيرها) إلى الملف: غلاف IExpress يرفض المفاتيح غير المعروفة برسالة «Command line option syntax error».
3. السجل: `C:\ProgramData\MILANO ZEUS ELITE\data\install.log` (+ `host.log` للخدمة).
4. البيانات: `C:\ProgramData\MILANO ZEUS ELITE\data`. الترقية بإعادة تشغيل المثبّت الأحدث؛ البيانات لا تُحذف. الإزالة: `C:\Program Files\MILANO ZEUS ELITE\uninstall.ps1` (تُبقي البيانات).
5. النسخ الاحتياطي/الاستعادة: `docs/WINDOWS_SERVICE.md` (الخدمة متوقفة أثناء الاستعادة: `Stop-Service MilanoServer`).
6. الاقتران مع iPhone/Android **غير متاح بعد** (loopback حتى TLS/R17).

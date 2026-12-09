# تنصيب Windows (حاسبة المكتب)
1. شغّل `MILANO-ZEUS-Setup.exe` بحساب مدير (سيطلب UAC). سيظهر تحذير SmartScreen لأن الملف غير موقّع: «مزيد من المعلومات ← تشغيل على أي حال».
2. ينتظر المثبّت حتى 30 ثانية للتحقق من `http://127.0.0.1:4848/api/v1/health`. النتيجة والسجل: `C:\ProgramData\MILANO ZEUS ELITE\data\install.log`.
3. إن ظهر `health did not answer` فالخدمة مثبّتة لكن لم تجب: أرسل لي `install.log` و`host.log` من المجلد نفسه. لا تُدخل بيانات حقيقية.
4. البيانات: `C:\ProgramData\MILANO ZEUS ELITE\data` (قاعدة `milano.db`). الترقية بإعادة تشغيل المثبّت الأحدث؛ لا تُحذف البيانات. الإزالة: `C:\Program Files\MILANO ZEUS ELITE\uninstall.ps1` (تُبقي البيانات).
5. النسخ الاحتياطي/الاستعادة: أوامر `--restore-backup` و`--set-backup-passphrase` في `docs/WINDOWS_SERVICE.md` بالمستودع (تُنفَّذ والخدمة متوقفة).
6. الاقتران مع iPhone/Android **غير متاح بعد**: السيرفر على loopback حتى اعتماد TLS (R17). 

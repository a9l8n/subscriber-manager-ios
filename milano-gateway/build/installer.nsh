; MILANO Connect Gateway — خطوات إضافية للمثبّت (NSIS عبر electron-builder)
; التثبيت لكل مستخدم بدون صلاحية مسؤول دائمة. إعداد الشبكة يطلب موافقة صريحة ثم UAC مرة وحدة.

!macro customInstall
  ${ifNot} ${isUpdated}
    IfSilent milano_skip_net
    MessageBox MB_YESNO|MB_ICONQUESTION "حتى يكدر الآيفون يوصل للبرنامج بنفس الشبكة، لازم نضيف قاعدة بجدار حماية ويندوز للمنفذ 8765:$\r$\n• للشبكات الخاصة (البيت/الشغل) فقط$\r$\n• من نفس الشبكة المحلية فقط، مو من الإنترنت$\r$\n• وننظف تحويل المنافذ القديم الخاص بالنسخة السابقة إذا موجود$\r$\n$\r$\nراح يطلب ويندوز موافقة المسؤول مرة وحدة. توافق؟" IDNO milano_skip_net
      ExecShellWait "runas" "powershell.exe" '-NoProfile -ExecutionPolicy Bypass -WindowStyle Hidden -File "$INSTDIR\resources\network-fix.ps1" -Action fix -Port 8765' SW_HIDE
    milano_skip_net:
  ${endIf}
!macroend

!macro customUnInstall
  ${ifNot} ${isUpdated}
    IfSilent milano_un_silent
    MessageBox MB_YESNO|MB_ICONQUESTION|MB_DEFBUTTON2 "تريد تمسح بيانات البرنامج أيضاً؟$\r$\n(الطابور، المشتركين المزامَنين، جلسة واتساب، النسخ الاحتياطية، المفتاح)$\r$\n$\r$\nاختر «لا» حتى تبقى البيانات وترجع تشتغل إذا نصّبت البرنامج من جديد." IDNO milano_keep
      RMDir /r "$APPDATA\MILANO Connect Gateway"
    milano_keep:
    MessageBox MB_YESNO|MB_ICONQUESTION "تشيل قاعدة جدار الحماية الخاصة بالبرنامج؟ (يطلب موافقة المسؤول)" IDNO milano_un_done
      ExecShellWait "runas" "powershell.exe" `-NoProfile -ExecutionPolicy Bypass -WindowStyle Hidden -Command "Get-NetFirewallRule -DisplayName 'MILANO Connect Gateway' -ErrorAction SilentlyContinue | Remove-NetFirewallRule"` SW_HIDE
    milano_un_done:
    milano_un_silent:
  ${endIf}
!macroend

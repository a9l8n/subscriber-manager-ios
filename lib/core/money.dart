/// قراءة المبالغ بنظام الآلاف: 35 → 35,000 (أي رقم بين 1 و999 يُضرب بـ 1000).
/// الصفر يبقى صفراً، والأرقام العربية والفواصل مقبولة.
double? parseMoney(String raw) {
  const ar = '٠١٢٣٤٥٦٧٨٩';
  var t = raw.trim().replaceAll(',', '').replaceAll('٬', '');
  for (var i = 0; i < 10; i++) {
    t = t.replaceAll(ar[i], '$i');
  }
  final v = double.tryParse(t);
  if (v == null) return null;
  return v > 0 && v < 1000 ? v * 1000 : v;
}

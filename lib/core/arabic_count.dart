/// عدّ الوحدات بالعراقية الفصيحة: مفرد، مثنى، جمع (3–10)، ثم المفرد بعد 10.
/// نص عرض فقط؛ منطق التشخيص لا يعتمد عليه.
class ArabicCount {
  const ArabicCount._();

  static String unit(int n, String one, String two, String few, String many) {
    if (n == 1) return one;
    if (n == 2) return two;
    if (n >= 3 && n <= 10) return '$n $few';
    return '$n $many';
  }

  static String days(int n) => unit(n, 'يوم', 'يومين', 'أيام', 'يوم');
  static String hours(int n) => unit(n, 'ساعة', 'ساعتين', 'ساعات', 'ساعة');
  static String minutes(int n) => unit(n, 'دقيقة', 'دقيقتين', 'دقايق', 'دقيقة');
}

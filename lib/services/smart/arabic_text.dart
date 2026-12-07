/// تطبيع النص العربي للبحث: يوحّد الهمزات والياء والتاء المربوطة ويحذف التشكيل والتطويل،
/// ويحوّل الأرقام العربية/الفارسية إلى لاتينية.
class ArabicText {
  static const _arDigits = '٠١٢٣٤٥٦٧٨٩';
  static const _faDigits = '۰۱۲۳۴۵۶۷۸۹';

  static final RegExp _marks = RegExp('[ً-ٰٟـ]');
  static final RegExp _spaces = RegExp(r'\s+');

  static String normalize(String input) {
    final b = StringBuffer();
    for (final unit in input.toLowerCase().runes) {
      var ch = String.fromCharCode(unit);
      final a = _arDigits.indexOf(ch);
      final f = _faDigits.indexOf(ch);
      if (a >= 0) {
        ch = '$a';
      } else if (f >= 0) {
        ch = '$f';
      } else {
        switch (ch) {
          case 'أ':
          case 'إ':
          case 'آ':
          case 'ٱ':
            ch = 'ا';
            break;
          case 'ى':
          case 'ئ':
            ch = 'ي';
            break;
          case 'ؤ':
            ch = 'و';
            break;
          case 'ة':
            ch = 'ه';
            break;
          case '،':
          case '٫':
          case '٬':
            ch = ' ';
            break;
        }
      }
      b.write(ch);
    }
    return b.toString().replaceAll(_marks, '').replaceAll(_spaces, ' ').trim();
  }

  /// أرقام الهاتف: يحذف كل شيء عدا الأرقام ويحوّل 964 الدولية إلى 0 المحلية.
  static String digitsOnly(String input) {
    var d = normalize(input).replaceAll(RegExp(r'[^0-9]'), '');
    if (d.startsWith('00964')) d = '0${d.substring(5)}';
    if (d.startsWith('964')) d = '0${d.substring(3)}';
    return d;
  }
}

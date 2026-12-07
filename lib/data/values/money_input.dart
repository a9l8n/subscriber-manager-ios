/// توحيد أرقام الإدخال المالي (عربية-هندية، فارسية، إنجليزية) دون تغيير
/// دلالات حقل المبلغ الحالي في `lib/core/money.dart`:
/// - الصفر يبقى صفراً.
/// - أي رقم موجب بين 1 و999 يُضرب بألف (35 → 35,000).
/// - الفواصل (`,` و`٬`) تُحذف.
class MoneyInput {
  const MoneyInput._();

  static String toAsciiDigits(String input) {
    final buffer = StringBuffer();
    for (final rune in input.runes) {
      if (rune >= 0x0660 && rune <= 0x0669) {
        buffer.writeCharCode(rune - 0x0660 + 0x30); // ٠-٩
      } else if (rune >= 0x06F0 && rune <= 0x06F9) {
        buffer.writeCharCode(rune - 0x06F0 + 0x30); // ۰-۹
      } else {
        buffer.writeCharCode(rune);
      }
    }
    return buffer.toString();
  }

  static double? parse(String raw) {
    final text = toAsciiDigits(raw)
        .trim()
        .replaceAll(',', '')
        .replaceAll('\u066C', '');
    final value = double.tryParse(text);
    if (value == null) return null;
    return value > 0 && value < 1000 ? value * 1000 : value;
  }
}

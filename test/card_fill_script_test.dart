// سكربت تعبئة بطاقة تبادل: ما يلمس CVV، ما يضغط «دفع»، يحترم الإطار المحمي، والقيم مُرمَّزة بأمان.
import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:wakeel_app/services/card_fill_script.dart';

void main() {
  final probe = CardFillScript.probe();
  final fill = CardFillScript.fill('4111111111111111', '08', '29', 'ALI HASAN');

  test('الفحص بدون أي بيانات بطاقة، والتعبئة تحمل الرقم والانتهاء والاسم فقط', () {
    expect(probe, endsWith('("","","","",false)'));
    expect(fill, endsWith('("4111111111111111","08","29","ALI HASAN",true)'));
    expect(RegExp(r'\d{13,19}').hasMatch(probe), isFalse);
  });

  test('CVV يُستثنى قبل أي تعبئة، ولا يوجد أي ضغط زر أو إرسال نموذج', () {
    final cvv = fill.indexOf("if(k==='cvv'){st.cvv++;return;}");
    final doFill = fill.indexOf('if(!DOFILL) return;');
    expect(cvv, greaterThan(0));
    expect(doFill, greaterThan(cvv), reason: 'CVV يرجع قبل وصول التعبئة');
    for (final bad in ['.submit(', '.click(', 'requestSubmit', 'dispatchEvent(new w.MouseEvent', 'localStorage', 'document.cookie']) {
      expect(fill.contains(bad), isFalse, reason: bad);
    }
  });

  test('الإطار من نطاق آخر يُحسب محمي ولا نحاول تجاوزه', () {
    expect(fill, contains('try{d=f.contentDocument;}catch(x){d=null;}'));
    expect(fill, contains('else st.blocked++;'));
  });

  test('القيم مرمّزة JSON: اسم فيه علامات ما يكسر السكربت', () {
    final s = CardFillScript.fill('4111111111111111', '08', '29', 'O"Brien\');</script>');
    expect(s, contains(jsonEncode('O"Brien\');</script>')));
    expect(s, isNot(contains('"O"Brien')));
  });

  test('قراءة النتيجة: نص JSON، نص داخل نص، أو قيمة تالفة', () {
    const st = '{"fields":3,"number":1,"expiry":1,"cvv":1,"filled":2,"frames":0,"blocked":0}';
    expect(CardFillScript.parse(st)['filled'], 2);
    expect(CardFillScript.parse(jsonEncode(st))['number'], 1);
    expect(CardFillScript.parse('garbage'), isEmpty);
    expect(CardFillScript.parse(null), isEmpty);
  });
}

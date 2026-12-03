import 'dart:convert';

/// سكربت صفحة الدفع (تبادل): يفحص حقول البطاقة أو يعبّيها في الصفحة وفي الإطارات من نفس النطاق فقط.
/// - ما يقرأ ولا يعبّي CVV أبداً (يتعرّف عليه حتى يستثنيه).
/// - ما يضغط زر الدفع ولا يرسل النموذج: الدفع دائماً بيد المستخدم.
/// - الإطار من نطاق آخر (iframe محمي من مزوّد الدفع) يُحسب «محمي» ولا نحاول تجاوزه.
/// يرجع JSON بالأعداد فقط (بلا أي قيمة): {fields, number, expiry, cvv, filled, frames, blocked}.
class CardFillScript {
  const CardFillScript._();

  static const _body = r'''
(function(NUM,MM,YY,NAME,DOFILL){
 function lbl(e){var t='';try{if(e.id){var l=e.ownerDocument.querySelector('label[for="'+e.id+'"]');if(l)t+=' '+l.textContent;}
  var p=e.closest&&e.closest('label');if(p)t+=' '+p.textContent;}catch(x){}return t;}
 function at(e){return ((e.autocomplete||'')+' '+(e.name||'')+' '+(e.id||'')+' '+(e.placeholder||'')+' '+
  (e.getAttribute('aria-label')||'')+' '+(e.getAttribute('data-name')||'')+' '+(e.getAttribute('data-encrypted-name')||'')+' '+lbl(e)).toLowerCase();}
 function kind(e){var a=at(e);
  if(/cvv|cvc|cv2|csc|security.?code|card.?code|رمز.?(الأمان|التحقق)|الرمز.?السري/.test(a)) return 'cvv';
  if(/cc-number|card.?(number|no|num)|cardnumber|\bpan\b|رقم.?البطاقة/.test(a)) return 'num';
  if(/cc-name|holder|name.?on.?card|cardholder|اسم.?(حامل|صاحب)/.test(a)) return 'name';
  if(/cc-exp-month|exp.?month|expmonth|\bmm\b|الشهر/.test(a)) return 'mm';
  if(/cc-exp-year|exp.?year|expyear|\byy(yy)?\b|السنة/.test(a)) return 'yy';
  if(/cc-exp|expir|\bexp\b|انتهاء|الصلاحية/.test(a)) return 'exp';
  return '';}
 function setv(el,v){
  if(!el||el.value===v) return 0;
  var w=el.ownerDocument.defaultView||window;
  var proto=el.tagName==='SELECT'?w.HTMLSelectElement.prototype:w.HTMLInputElement.prototype;
  Object.getOwnPropertyDescriptor(proto,'value').set.call(el,v);
  ['input','change','blur'].forEach(function(t){el.dispatchEvent(new w.Event(t,{bubbles:true}));});
  return 1;}
 function pick(el,v){
  if(el.tagName!=='SELECT') return setv(el,v);
  for(var i=0;i<el.options.length;i++){var o=el.options[i];
   if(o.value===v||o.text.trim()===v||parseInt(o.value)===parseInt(v)||(v.length===2&&(o.value==='20'+v||o.text.trim()==='20'+v))){return setv(el,o.value);}}
  return 0;}
 var st={fields:0,number:0,expiry:0,cvv:0,filled:0,frames:0,blocked:0};
 function scan(doc,depth){
  [].slice.call(doc.querySelectorAll('input,select')).forEach(function(e){
   if(e.disabled||/hidden|checkbox|radio|submit|button|password/.test(e.type)) return;
   var k=kind(e); if(!k) return;
   st.fields++;
   if(k==='cvv'){st.cvv++;return;}
   if(k==='num') st.number++;
   if(k==='mm'||k==='yy'||k==='exp') st.expiry++;
   if(!DOFILL) return;
   if(k==='num') st.filled+=setv(e,NUM);
   else if(k==='name') st.filled+=NAME?setv(e,NAME):0;
   else if(k==='mm') st.filled+=pick(e,MM);
   else if(k==='yy') st.filled+=pick(e,YY);
   else if(k==='exp') st.filled+=setv(e,(e.maxLength===4)?MM+YY:MM+'/'+YY);
  });
  if(depth>3) return;
  [].slice.call(doc.querySelectorAll('iframe,frame')).forEach(function(f){
   st.frames++;
   var d=null; try{d=f.contentDocument;}catch(x){d=null;}
   if(d&&d.body) scan(d,depth+1); else st.blocked++;
  });
 }
 try{scan(document,0);}catch(x){}
 return JSON.stringify(st);
})''';

  /// فحص فقط (بدون بيانات بطاقة).
  static String probe() => '$_body("","","","",false)';

  /// تعبئة بطاقة محفوظة (الرقم والانتهاء والاسم فقط — CVV مو جزء من البطاقة المحفوظة أصلاً).
  static String fill(String number, String month, String year, String name) =>
      '$_body(${jsonEncode(number)},${jsonEncode(month)},${jsonEncode(year)},${jsonEncode(name)},true)';

  /// قراءة نتيجة السكربت (WKWebView يرجعها نص JSON وأحياناً نص داخل نص).
  static Map<String, int> parse(Object? r) {
    try {
      dynamic d = jsonDecode('$r');
      if (d is String) d = jsonDecode(d);
      if (d is! Map) return const {};
      return {for (final e in d.entries) '${e.key}': (e.value as num?)?.toInt() ?? 0};
    } catch (_) {
      return const {};
    }
  }
}

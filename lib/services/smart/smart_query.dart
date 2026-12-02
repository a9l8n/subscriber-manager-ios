import '../../core/arabic_count.dart';
import 'arabic_text.dart';
import 'smart_engine.dart';
import '../../models/subscriber.dart';

enum QConn { any, online, offline }

enum QSub { any, active, nearEnd, expired }

/// عبارة بحث مفهومة محلياً (بدون أي خدمة خارجية). الجزء غير المفهوم يبقى نصاً للبحث.
class SmartQuery {
  final String text; // نص مطبَّع للبحث الحر (اسم/هاتف/FAT/IP...)
  final QConn conn;
  final QSub sub;
  final bool debtOnly;
  final double? minDebt;
  final int? exactDays; // 0 اليوم، 1 غداً
  final int? withinDays;
  final bool weakSignal;
  final bool needsReminder;
  final bool suspendedOnly;

  const SmartQuery({
    this.text = '',
    this.conn = QConn.any,
    this.sub = QSub.any,
    this.debtOnly = false,
    this.minDebt,
    this.exactDays,
    this.withinDays,
    this.weakSignal = false,
    this.needsReminder = false,
    this.suspendedOnly = false,
  });

  bool get hasStructured =>
      conn != QConn.any ||
      sub != QSub.any ||
      debtOnly ||
      minDebt != null ||
      exactDays != null ||
      withinDays != null ||
      weakSignal ||
      needsReminder ||
      suspendedOnly;

  bool get isEmpty => text.isEmpty && !hasStructured;

  /// وصف مقروء للفلاتر المفهومة (يظهر كشريحة تحت البحث حتى يعرف المستخدم ما فُهم).
  List<String> get chips => [
        if (conn == QConn.online) 'متصلون',
        if (conn == QConn.offline) 'غير متصلين',
        if (sub == QSub.active) 'ساري',
        if (sub == QSub.nearEnd) 'قرب الانتهاء',
        if (sub == QSub.expired) 'منتهي',
        if (debtOnly && minDebt == null) 'مدينون',
        if (minDebt != null) 'دين > ${minDebt!.round()}',
        if (exactDays == 0) 'اليوم يخلص',
        if (exactDays == 1) 'باچر يخلص',
        if (withinDays != null) 'خلال ${ArabicCount.days(withinDays!)}',
        if (weakSignal) 'إشارة ضعيفة',
        if (needsReminder) 'يحتاج تذكير',
        if (suspendedOnly) 'مقطوع إدارياً',
      ];

  static final _offline =
      RegExp(r'غير\s+(ال)?متصل(ين|ون|ه)?|اوفلاين|offline');
  static final _online = RegExp(r'(?<![ء-ي])(ال)?متصل(ين|ون|ه)?(?![ء-ي])|online');
  static final _expired = RegExp(r'(?<![ء-ي])(ال)?منتهي(ن|ه|ين|ون)?(?![ء-ي])|expired');
  static final _near = RegExp(r'قريب(ين|ه)?\s+(من\s+)?(ال)?انتهاء|قرب\s+(ال)?انتهاء');
  static final _ends = RegExp(r'(?<![ء-ي])(ت|ي|س)نته(ي|ون)(?![ء-ي])');
  static final _active = RegExp(r'(?<![ء-ي])(ال)?ساري(ه|ين|ون)?(?![ء-ي])');
  static final _debt = RegExp(r'(?<![ء-ي])(ال)?(مدين(ين|ون)?|مديون(ين)?|ديون|دين)(?![ء-ي])');
  static final _min = RegExp(
      r'ب?(?:اكثر\s+من|فوق|اكبر\s+من|اعلي\s+من|>)\s*(\d+(?:\.\d+)?)\s*(الف|الاف|k)?(?:\s*دينار)?');
  static final _tomorrow = RegExp(r'(?<![ء-ي])(غدا|بكره|باجر)(?![ء-ي])');
  static final _today = RegExp(r'(?<![ء-ي])(اليوم)(?![ء-ي])');
  static final _week = RegExp(r'(هذا|هاذا)\s+(ال)?اسبوع|خلال\s+(ال)?اسبوع');
  static final _month = RegExp(r'(هذا|هاذا)\s+(ال)?شهر');
  static final _remind = RegExp(r'يحتاج(ون)?\s*(الي)?\s*تذكير|بحاجه\s+(الي\s+)?تذكير|تذكير');
  static final _susp = RegExp(r'مقطوع(ين|ه)?|موقوف(ين|ه)?');
  static final _stop = RegExp(
      r'(?<![ء-ي])(ال)?(مشترك(ين|ون)?|المشتركين|الذين|الذي|اصحاب|صاحب|اشتراكاتهم|اشتراكهم|اشتراكات|اشتراك|الاشاره|اشاره|الضعيفه|ضعيفه|ضعيف|سيئه|الذين|بدين|دينار|الف|الاف|من|الي|الى|في|و)(?![ء-ي])');

  static SmartQuery parse(String raw) {
    var t = ' ${ArabicText.normalize(raw)} ';
    var conn = QConn.any;
    var sub = QSub.any;
    var debtOnly = false;
    double? minDebt;
    int? exact;
    int? within;
    var weak = false;
    var remind = false;
    var susp = false;

    bool take(RegExp r) {
      if (!r.hasMatch(t)) return false;
      t = t.replaceAll(r, ' ');
      return true;
    }

    final m = _min.firstMatch(t);
    if (m != null && _debt.hasMatch(t)) {
      var v = double.tryParse(m.group(1)!) ?? 0;
      if (m.group(2) != null) v *= 1000;
      minDebt = v;
      debtOnly = true;
      t = t.replaceFirst(m.group(0)!, ' ');
    }
    if (take(_debt)) debtOnly = true;

    if (take(_offline)) {
      conn = QConn.offline;
    } else if (take(_online)) {
      conn = QConn.online;
    }
    if (take(_expired)) sub = QSub.expired;
    if (take(_near)) sub = QSub.nearEnd;
    if (take(_active)) sub = QSub.active;
    if (take(_ends)) {
      if (sub == QSub.any) sub = QSub.nearEnd;
      if (take(_tomorrow)) {
        exact = 1;
      } else if (take(_today)) {
        exact = 0;
      } else if (take(_week)) {
        within = 7;
      } else if (take(_month)) {
        within = 30;
      }
    } else {
      if (take(_week)) within = 7;
      if (take(_month)) within = 30;
    }
    if (RegExp(r'اشار').hasMatch(t) && RegExp(r'ضعيف|سيئ').hasMatch(t)) {
      weak = true;
      t = t.replaceAll(RegExp(r'(ال)?اشار(ه|ات)?'), ' ');
      t = t.replaceAll(RegExp(r'(ال)?(ضعيف(ه)?|سيئه)'), ' ');
    }
    if (take(_remind)) remind = true;
    if (take(_susp)) susp = true;
    t = t.replaceAll(_stop, ' ');
    t = t.replaceAll(RegExp(r'\s+'), ' ').trim();
    // رقم وحيد بقي بعد التحليل مثل «50» لا يُعدّ نص بحث لأنه جزء من عبارة الدين
    return SmartQuery(
      text: t,
      conn: conn,
      sub: sub,
      debtOnly: debtOnly,
      minDebt: minDebt,
      exactDays: exact,
      withinDays: within,
      weakSignal: weak,
      needsReminder: remind,
      suspendedOnly: susp,
    );
  }

  /// يطبّق الشروط المنظّمة (بدون النص الحر).
  bool accepts(Subscriber s, SmartVerdict v) {
    final expired = s.status == SubStatus.expired;
    if (conn == QConn.online && !(s.connected && !s.suspended)) return false;
    if (conn == QConn.offline && !v.offline) return false;
    if (sub == QSub.expired && !expired) return false;
    if (sub == QSub.nearEnd && s.status != SubStatus.nearEnd) return false;
    if (sub == QSub.active && s.status != SubStatus.active) return false;
    if (debtOnly && s.debt <= 0) return false;
    if (minDebt != null && s.debt <= minDebt!) return false;
    if (exactDays != null && (expired || s.daysLeft != exactDays)) return false;
    if (withinDays != null && (expired || s.daysLeft > withinDays!)) {
      return false;
    }
    if (weakSignal && !v.weakSignal) return false;
    if (needsReminder && !v.needsReminder) return false;
    if (suspendedOnly && !s.suspended) return false;
    return true;
  }

  /// مطابقة النص الحر مع حقل «مبحوث» جاهز (مطبَّع مسبقاً) وأرقام الهاتف.
  bool textMatches(String normalizedHaystack, String phoneDigits) {
    if (text.isEmpty) return true;
    for (final tok in text.split(' ')) {
      if (tok.isEmpty) continue;
      final digits = tok.replaceAll(RegExp(r'[^0-9]'), '');
      final isNumeric = digits.length == tok.length && digits.length >= 3;
      if (isNumeric && phoneDigits.contains(ArabicText.digitsOnly(tok))) {
        continue;
      }
      if (!normalizedHaystack.contains(tok)) return false;
    }
    return true;
  }
}

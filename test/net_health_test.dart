// تقييم صحة الشبكة: سقوف الدرجة، Bufferbloat، وتصنيف الاستخدام (قواعد صريحة وقابلة للتفسير).
// يتضمن حالة الفحص الفعلي من Build #110: سرعة جيدة مع ازدحام شديد لا يجوز أن تعطي «ممتاز».
import 'package:flutter_test/flutter_test.dart';
import 'package:wakeel_app/services/diag_engine.dart';
import 'package:wakeel_app/services/net_health.dart';
import 'package:wakeel_app/services/net_probe.dart';

const _conf = Confidence(75, 'متوسطة', [], {});

DiagInput _in({
  double? dl = 58.3,
  double? ul = 18.0,
  int? ping = 41,
  int? jitter = 6,
  int? loadedDown = 157,
  int? loadedUp = 370,
  double? plan,
  OnuReading? onu,
  Confidence conf = _conf,
}) =>
    DiagInput(
      dl: dl,
      ul: ul,
      ping: ping,
      jitter: jitter,
      httpFail: 0,
      loadedDown: loadedDown,
      loadedUp: loadedUp,
      planMbps: plan,
      onu: onu,
      link: 'ethernet',
      confidence: conf,
    );

void main() {
  group('Bufferbloat', () {
    test('درجات الزيادة عن التأخير الأساسي', () {
      BloatGrade? g(int d) =>
          BloatReport(baseline: 40, loadedDown: 40 + d).grade;
      expect(g(10), BloatGrade.a);
      expect(g(20), BloatGrade.a);
      expect(g(21), BloatGrade.b);
      expect(g(60), BloatGrade.b);
      expect(g(61), BloatGrade.c);
      expect(g(150), BloatGrade.c);
      expect(g(151), BloatGrade.d);
    });
    test('القياس الحقيقي: +116 تحميل، +329 رفع → D وشديد', () {
      const b = BloatReport(baseline: 41, loadedDown: 157, loadedUp: 370);
      expect(b.deltaDown, 116);
      expect(b.deltaUp, 329);
      expect(b.worstDelta, 329);
      expect(b.grade, BloatGrade.d);
      expect(b.critical, isTrue);
    });
    test('بلا عينات كافية (null): لا درجة مؤكدة ولا شدة', () {
      const b = BloatReport(baseline: 41);
      expect(b.grade, isNull);
      expect(b.critical, isFalse);
      expect(b.gradeLetter, '—');
    });
    test('الاقتراحات لا تجزم بأن الراوتر هو السبب', () {
      final all = BloatReport.suggestions.join(' ');
      expect(all, contains('الراوتر'));
      expect(all, contains('الواي فاي'));
      expect(all, contains('مسار الشبكة'));
      expect(all, contains('ما نگدر نجزم'));
    });
  });

  group('تصنيف الاستخدام', () {
    UsageVerdict v(List<UsageVerdict> l, String k) =>
        l.firstWhere((e) => e.key == k);
    const bad = BloatReport(baseline: 41, loadedDown: 157, loadedUp: 370);

    test('فحص Build #110: الألعاب والمكالمات «بشروط» لا «يناسب»', () {
      final l = UsageAssessor.assess(
          dl: 58.3, ul: 18, ping: 41, jitter: 6, failPct: 0, bloat: bad);
      expect(v(l, 'video4k').fit, UsageFit.fits);
      expect(v(l, 'gaming').fit, UsageFit.conditional);
      expect(v(l, 'calls').fit, UsageFit.conditional);
      expect(v(l, 'upload').fit, UsageFit.conditional);
      expect(v(l, 'gaming').reason, contains('ما نضمن'));
    });
    test('نفس القياس بلا ازدحام: الألعاب والمكالمات تناسب', () {
      const ok = BloatReport(baseline: 41, loadedDown: 50, loadedUp: 55);
      final l = UsageAssessor.assess(
          dl: 58.3, ul: 18, ping: 41, jitter: 6, failPct: 0, bloat: ok);
      expect(v(l, 'gaming').fit, UsageFit.fits);
      expect(v(l, 'calls').fit, UsageFit.fits);
    });
    test('الازدحام لا يرفع حالة سيئة أصلاً', () {
      final l = UsageAssessor.assess(
          dl: 1, ul: 0.5, ping: 300, jitter: 80, failPct: 10, bloat: bad);
      expect(v(l, 'gaming').fit, UsageFit.notNow);
      expect(v(l, 'calls').fit, UsageFit.notNow);
      expect(v(l, 'video4k').fit, UsageFit.notNow);
    });
    test('قياس مفقود = غير معروف (لا تخمين)', () {
      final l = UsageAssessor.assess(dl: 50, ul: null, ping: null, jitter: null);
      expect(v(l, 'calls').fit, UsageFit.unknown);
      expect(v(l, 'gaming').fit, UsageFit.unknown);
      expect(v(l, 'upload').fit, UsageFit.unknown);
      expect(v(l, 'video4k').fit, UsageFit.fits);
    });
    test('تسميات الحالات الثلاث', () {
      expect(UsageAssessor.fitLabel(UsageFit.fits), 'يناسب');
      expect(UsageAssessor.fitLabel(UsageFit.conditional), 'يناسب بشروط');
      expect(UsageAssessor.fitLabel(UsageFit.notNow), 'ما يناسب حالياً');
    });
  });

  group('الدرجة العامة: السقوف', () {
    test('سرعة جيدة + ازدحام شديد: لا «ممتاز» والدرجة ≤ 60 مع السبب', () {
      final r = DiagAnalyzer.analyze(_in());
      expect(r.rawScore, isNotNull);
      expect(r.score!, lessThanOrEqualTo(60));
      expect(r.score!, lessThan(r.rawScore!));
      expect(r.grade, isNot('ممتاز'));
      expect(r.reasons.join(' '), contains('ازدحام شديد'));
    });
    test('الدرجة = min(الخام، أصغر سقف)', () {
      final r = DiagAnalyzer.analyze(_in());
      final minCap = r.caps.map((c) => c.max).reduce((a, b) => a < b ? a : b);
      expect(r.score, r.rawScore! < minCap ? r.rawScore : minCap);
    });
    test('قياس تحت الحمل مفقود: لا ممتاز (سقف 84 تحت حد الممتاز 85)', () {
      final r = DiagAnalyzer.analyze(
          _in(dl: 90, plan: 100, loadedDown: null, loadedUp: null));
      expect(r.score!, lessThanOrEqualTo(84));
      expect(r.grade, isNot('ممتاز'));
      expect(r.reasons.join(' '), contains('ما اتقاس'));
    });
    test('بلا باقة مؤكدة: مكوّن السرعة لا يبلغ 100', () {
      final r = DiagAnalyzer.analyze(_in(dl: 500, loadedDown: 45, loadedUp: 48));
      expect(r.parts['السرعة'], lessThanOrEqualTo(85));
    });
    test('شبكة سليمة فعلاً بكل القياسات: تبقى عالية', () {
      final r = DiagAnalyzer.analyze(
          _in(dl: 95, plan: 100, ping: 25, jitter: 3, loadedDown: 35, loadedUp: 40));
      expect(r.score!, greaterThanOrEqualTo(85));
      expect(r.reasons, isEmpty);
    });
    test('الألياف: فئة غير مؤكدة لا تمنح 100/100', () {
      final onu = OnuReading(
          rxDbm: -18, ponState: 'O5', model: 'غير معروف', spec: OnuSpec.classB);
      final r = DiagAnalyzer.analyze(
          _in(dl: 95, plan: 100, loadedDown: 45, loadedUp: 48, onu: onu));
      expect(r.parts['الألياف'], lessThanOrEqualTo(85));
    });
    test('إشارة ضوئية سيئة مؤكدة تسقط الدرجة ≤ 50', () {
      final onu = OnuReading(
          rxDbm: -33,
          ponState: 'O5',
          spec: OnuSpec.forClass('B+', confirmed: true));
      final r = DiagAnalyzer.analyze(
          _in(dl: 95, plan: 100, loadedDown: 45, loadedUp: 48, onu: onu));
      expect(r.score!, lessThanOrEqualTo(50));
    });
  });
}

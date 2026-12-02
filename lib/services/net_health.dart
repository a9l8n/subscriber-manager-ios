// منطق تقييم الشبكة القابل للاختبار (بلا واجهة): Bufferbloat، تصنيف الاستخدام، وسقوف الدرجة العامة.
// نصوص العرض هنا قصيرة ومنفصلة عن العتبات، فتغيير اللهجة لا يمس المنطق.

import 'dart:math' as math;

/// درجة Bufferbloat حسب زيادة التأخير تحت الحمل (ms) عن التأخير الأساسي.
enum BloatGrade { a, b, c, d }

/// تأخير أساسي وتأخيران تحت الحمل (وسيط عينات كافية فقط؛ null = عينات غير كافية).
class BloatReport {
  final int? baseline;
  final int? loadedDown;
  final int? loadedUp;
  const BloatReport({this.baseline, this.loadedDown, this.loadedUp});

  int? get deltaDown =>
      baseline == null || loadedDown == null ? null : loadedDown! - baseline!;
  int? get deltaUp =>
      baseline == null || loadedUp == null ? null : loadedUp! - baseline!;

  /// أسوأ زيادة (تحميل أو رفع). null = لا قياس صالح فلا درجة مؤكدة.
  int? get worstDelta {
    final v = [deltaDown, deltaUp].whereType<int>();
    return v.isEmpty ? null : v.reduce(math.max);
  }

  BloatGrade? get grade {
    final d = worstDelta;
    if (d == null) return null;
    if (d <= 20) return BloatGrade.a;
    if (d <= 60) return BloatGrade.b;
    if (d <= 150) return BloatGrade.c;
    return BloatGrade.d;
  }

  /// ازدحام شديد: زيادة ≥ 300ms (يُسقط الدرجة العامة بقوة).
  bool get critical => (worstDelta ?? 0) >= 300;

  String get gradeLetter => switch (grade) {
        BloatGrade.a => 'A',
        BloatGrade.b => 'B',
        BloatGrade.c => 'C',
        BloatGrade.d => 'D',
        null => '—',
      };

  /// خطوات مقترحة؛ كلها يدوية، ولا شي يُنفَّذ على الراوتر تلقائياً.
  /// الازدحام قد يكون بالراوتر أو الواي فاي أو مسار الشبكة أو جهة أخرى، فلا نجزم بالسبب.
  static const suggestions = <String>[
    'الازدحام تحت الحمل قد يكون بالراوتر أو الواي فاي أو مسار الشبكة أو جهة أخرى؛ ما نگدر نجزم بالسبب من هذا الفحص.',
    'أعد الفحص بكيبل مباشر (بدل الواي فاي) إن أمكن لعزل الواي فاي.',
    'إذا الراوتر يدعم SQM أو QoS جرّب تفعيله.',
    'تجريبياً: حدّد السرعة بالراوتر أقل بـ5–10% من الباقة ثم أعد القياس وقارن.',
  ];
}

/// ثلاث حالات للاستخدام. unknown = القياس اللازم غير متوفر (لا نخمّن).
enum UsageFit { fits, conditional, notNow, unknown }

class UsageVerdict {
  final String key; // video4k / calls / gaming / browsing / upload
  final UsageFit fit;
  final String reason;
  const UsageVerdict(this.key, this.fit, this.reason);
}

class UsageAssessor {
  const UsageAssessor._();

  static const names = {
    'video4k': 'فيديو 4K',
    'calls': 'مكالمات فيديو',
    'gaming': 'ألعاب أونلاين',
    'browsing': 'تصفح وتواصل',
    'upload': 'رفع الملفات',
  };

  static UsageFit _down(UsageFit f) => switch (f) {
        UsageFit.fits => UsageFit.conditional,
        UsageFit.conditional => UsageFit.conditional,
        _ => f,
      };

  /// التقييم يعتمد على السرعة والاستجابة والتذبذب والاستقرار والتأخير تحت الحمل.
  /// لا نضمن جودة الألعاب لأنها تحتاج قياساً لخوادمها نفسها.
  static List<UsageVerdict> assess({
    double? dl,
    double? ul,
    int? ping,
    int? jitter,
    double? failPct,
    BloatReport bloat = const BloatReport(),
  }) {
    final g = bloat.grade;
    final heavyLoad = g == BloatGrade.d;
    final loadNote = bloat.worstDelta == null
        ? ''
        : ' والتأخير يرتفع +${bloat.worstDelta}ms تحت الحمل';

    // فيديو 4K: يعتمد على سرعة التحميل
    final UsageVerdict v4k;
    if (dl == null) {
      v4k = const UsageVerdict('video4k', UsageFit.unknown, 'ما اتقاس التحميل.');
    } else if (dl >= 25) {
      v4k = const UsageVerdict('video4k', UsageFit.fits, 'سرعة التحميل كافية.');
    } else if (dl >= 15) {
      v4k = const UsageVerdict('video4k', UsageFit.conditional,
          'تكفي لجهاز واحد وبدون استخدام ثقيل بنفس الوقت.');
    } else {
      v4k = const UsageVerdict('video4k', UsageFit.notNow, 'سرعة التحميل قليلة.');
    }

    // مكالمات الفيديو: رفع + استجابة + تذبذب + استقرار تحت الحمل
    final UsageVerdict calls;
    if (ul == null || ping == null || jitter == null) {
      calls = const UsageVerdict('calls', UsageFit.unknown,
          'ما اكتمل قياس الرفع أو الاستجابة.');
    } else {
      var f = ul >= 3 && ping <= 100 && jitter <= 30
          ? UsageFit.fits
          : (ul >= 1.5 && ping <= 200 ? UsageFit.conditional : UsageFit.notNow);
      var why = f == UsageFit.fits
          ? 'الرفع والاستجابة والتذبذب مناسبة.'
          : (f == UsageFit.conditional
              ? 'القياس على الحد: الرفع أو الاستجابة أو التذبذب غير مريح.'
              : 'الرفع أو الاستجابة ما تكفي.');
      if (f == UsageFit.fits && heavyLoad) {
        f = _down(f);
        why = 'مناسبة وكت الخط فاضي$loadNote؛ تتقطع المكالمة لو أحد يستخدم الخط بنفس الوقت.';
      }
      calls = UsageVerdict('calls', f, why);
    }

    // الألعاب: استجابة وتذبذب واستقرار، بلا ضمان لخوادم اللعبة
    final UsageVerdict gaming;
    if (ping == null || jitter == null) {
      gaming = const UsageVerdict('gaming', UsageFit.unknown,
          'ما اكتمل قياس الاستجابة.');
    } else {
      final fl = failPct ?? 0;
      var f = ping <= 60 && jitter <= 20 && fl < 1
          ? UsageFit.fits
          : (ping <= 100 && fl < 3 ? UsageFit.conditional : UsageFit.notNow);
      var why = f == UsageFit.fits
          ? 'الاستجابة والتذبذب مناسبين'
          : (f == UsageFit.conditional
              ? 'الاستجابة أو التذبذب على الحد'
              : 'الاستجابة عالية');
      if (f == UsageFit.fits && heavyLoad) {
        f = _down(f);
        why = 'الاستجابة ممتازة وكت الخط فاضي$loadNote؛ ما تستقر لو أحد يستخدم الخط بنفس الوقت';
      }
      gaming = UsageVerdict(
          'gaming', f, '$why. (ما نضمن جودة اللعبة بدون قياس لخوادمها.)');
    }

    // تصفح وتواصل
    final UsageVerdict browsing;
    if (dl == null || ping == null) {
      browsing = const UsageVerdict('browsing', UsageFit.unknown,
          'ما اكتمل القياس.');
    } else {
      var f = dl >= 5 && ping <= 150
          ? UsageFit.fits
          : (dl >= 2 ? UsageFit.conditional : UsageFit.notNow);
      var why = f == UsageFit.fits ? 'مناسب.' : 'السرعة أو الاستجابة على الحد.';
      if (f == UsageFit.fits && bloat.critical) {
        f = UsageFit.conditional;
        why = 'مناسب وكت الخط فاضي$loadNote.';
      }
      browsing = UsageVerdict('browsing', f, why);
    }

    // رفع الملفات
    final UsageVerdict upload;
    if (ul == null) {
      upload = const UsageVerdict('upload', UsageFit.unknown, 'ما اتقاس الرفع.');
    } else {
      var f = ul >= 10
          ? UsageFit.fits
          : (ul >= 3 ? UsageFit.conditional : UsageFit.notNow);
      var why = f == UsageFit.fits
          ? 'سرعة الرفع كافية.'
          : (f == UsageFit.conditional ? 'الرفع متوسط.' : 'الرفع قليل.');
      final up = bloat.deltaUp ?? 0;
      if (f == UsageFit.fits && up >= 150) {
        f = UsageFit.conditional;
        why = 'السرعة كافية، لكن الرفع يرفع التأخير +${up}ms ويبطّئ بقية الأجهزة.';
      }
      upload = UsageVerdict('upload', f, why);
    }

    return [v4k, calls, gaming, browsing, upload];
  }

  static String fitLabel(UsageFit f) => switch (f) {
        UsageFit.fits => 'يناسب',
        UsageFit.conditional => 'يناسب بشروط',
        UsageFit.notNow => 'ما يناسب حالياً',
        UsageFit.unknown => 'ما اتقاس',
      };
}

/// سقف للدرجة العامة سببه مشكلة مؤكدة؛ يمنع السرعة العالية من إخفاء مشكلة استقرار.
class ScoreCap {
  final int max;
  final String reason;
  const ScoreCap(this.max, this.reason);
}

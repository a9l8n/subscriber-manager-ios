/// إحصاءات سلسلة عينات السرعة (كل عينة نافذة [sampleMs] مللي ثانية، بعد الإحماء).
/// الذروة اللحظية لا تُحذف ولا تُخفى، لكنها تُعرض بوصفها لحظية وبجانبها الذروة المستدامة
/// (أفضل نافذة متصلة مدتها [sustainedMs])، حتى لا تُفهم قفزة قصيرة على أنها سرعة الخط.
class SpeedStats {
  const SpeedStats._();

  static const int sampleMs = 250;
  static const int sustainedMs = 2000;

  /// أعلى عينة منفردة (ذروة لحظية). null إن لم تتوفر عينات.
  static double? peakInstant(List<double> series) {
    if (series.isEmpty) return null;
    var m = series.first;
    for (final v in series) {
      if (v > m) m = v;
    }
    return m;
  }

  /// أعلى متوسط لنافذة متصلة من العينات (الذروة المستدامة). null إن كانت العينات أقل من النافذة.
  static double? sustainedPeak(List<double> series,
      {int windowMs = sustainedMs, int stepMs = sampleMs}) {
    final n = (windowMs / stepMs).round();
    if (n < 1 || series.length < n) return null;
    var sum = 0.0;
    for (var i = 0; i < n; i++) {
      sum += series[i];
    }
    var best = sum;
    for (var i = n; i < series.length; i++) {
      sum += series[i] - series[i - n];
      if (sum > best) best = sum;
    }
    return best / n;
  }

  /// نسبة الذروة اللحظية إلى المتوسط (تنبيه عند قفزات كبيرة غير ممثلة للخط).
  static double? burstRatio(List<double> series, double meanMbps) {
    final p = peakInstant(series);
    if (p == null || meanMbps <= 0) return null;
    return p / meanMbps;
  }
}

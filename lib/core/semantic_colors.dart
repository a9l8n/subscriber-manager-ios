import 'package:flutter/material.dart';

import '../services/smart/smart_engine.dart' show StatusKind;
import 'status_palette.dart';
import 'theme.dart';

/// الألوان الدلالية (جيد/تنبيه/سيئ/معلومة) وألوان سلاسل القياس، مربوطة بالثيم الحالي.
/// تُشتق من StatusPalette نفسها (نفس دلالات حالة الاشتراك) فوق سطح الثيم، مع تباين نص ≥ 4.5.
/// مسجّلة كـ ThemeExtension في كل الثيمات الستة والوضع الفاتح؛ و[of] يحسبها احتياطاً إن غابت.
@immutable
class SemanticColors extends ThemeExtension<SemanticColors> {
  final Color ok, warn, bad, info, debt, download, upload;
  const SemanticColors({
    required this.ok,
    required this.warn,
    required this.bad,
    required this.info,
    required this.debt,
    required this.download,
    required this.upload,
  });

  factory SemanticColors.from(ColorScheme cs) {
    // نفس درجة لون حالة الاشتراك، مقروءة فوق سطح الثيم نفسه (النص يُرسم على السطح).
    Color tone(StatusKind k) =>
        AppTheme.legible(StatusPalette.of(cs, k).fg, cs.surface);
    return SemanticColors(
      ok: tone(StatusKind.active),
      warn: tone(StatusKind.nearEnd),
      bad: tone(StatusKind.expired),
      info: tone(StatusKind.technical),
      debt: tone(StatusKind.debt),
      download: AppTheme.legible(cs.primary, cs.surface, min: 3),
      upload: AppTheme.legible(cs.tertiary, cs.surface, min: 3),
    );
  }

  static SemanticColors of(BuildContext context) {
    final t = Theme.of(context);
    return t.extension<SemanticColors>() ?? SemanticColors.from(t.colorScheme);
  }

  /// خلفية ناعمة بلون الحالة فوق سطح الثيم.
  static Color soft(Color c, Color surface, {double a = .12}) =>
      Color.alphaBlend(c.withOpacity(a), surface);

  @override
  SemanticColors copyWith(
          {Color? ok,
          Color? warn,
          Color? bad,
          Color? info,
          Color? debt,
          Color? download,
          Color? upload}) =>
      SemanticColors(
        ok: ok ?? this.ok,
        warn: warn ?? this.warn,
        bad: bad ?? this.bad,
        info: info ?? this.info,
        debt: debt ?? this.debt,
        download: download ?? this.download,
        upload: upload ?? this.upload,
      );

  @override
  SemanticColors lerp(ThemeExtension<SemanticColors>? other, double t) {
    if (other is! SemanticColors) return this;
    return SemanticColors(
      ok: Color.lerp(ok, other.ok, t)!,
      warn: Color.lerp(warn, other.warn, t)!,
      bad: Color.lerp(bad, other.bad, t)!,
      info: Color.lerp(info, other.info, t)!,
      debt: Color.lerp(debt, other.debt, t)!,
      download: Color.lerp(download, other.download, t)!,
      upload: Color.lerp(upload, other.upload, t)!,
    );
  }
}

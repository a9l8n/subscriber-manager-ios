import 'package:flutter/material.dart';

import '../services/smart/smart_engine.dart';
import 'theme.dart';

/// ألوان وأيقونات ونصوص حالة المشترك. الألوان المرجعية تُدمج مع ColorScheme الحالي
/// (خلفية البطاقة = لون الحالة بشفافية فوق سطح الثيم)، فتتغير مع الثيم والوضع الفاتح/الداكن،
/// ويُضبط لون النص ليبلغ تبايناً ≥ 4.5 فوق الخلفية الفعلية.
class StatusTone {
  final StatusKind kind;
  final Color fg; // نص/أيقونة مقروءة
  final Color bg; // خلفية ناعمة للبطاقة
  final Color bar; // شريط جانبي أقوى
  final IconData icon;
  final String label;
  const StatusTone(this.kind, this.fg, this.bg, this.bar, this.icon, this.label);
}

class StatusPalette {
  StatusPalette._();

  // مرجعية (الوضع الفاتح) — لا تُستعمل مباشرة داخل Widgets إلا عبر of()
  static const _base = <StatusKind, Color>{
    StatusKind.active: Color(0xFF19754E),
    StatusKind.nearEnd: Color(0xFF986014),
    StatusKind.expired: Color(0xFFB62F48),
    StatusKind.debt: Color(0xFF7045B0),
    StatusKind.technical: Color(0xFF18768E),
    StatusKind.suspended: Color(0xFF535E70),
  };

  // نصوص الوضع الداكن المرجعية
  static const _darkText = <StatusKind, Color>{
    StatusKind.active: Color(0xFF81DFB6),
    StatusKind.nearEnd: Color(0xFFFFCB82),
    StatusKind.expired: Color(0xFFFF9CA6),
    StatusKind.debt: Color(0xFFC9B0FF),
    StatusKind.technical: Color(0xFF8AD6ED),
    StatusKind.suspended: Color(0xFFB9C2D1),
  };

  static const _icon = <StatusKind, IconData>{
    StatusKind.active: Icons.check_circle_rounded,
    StatusKind.nearEnd: Icons.schedule_rounded,
    StatusKind.expired: Icons.autorenew_rounded,
    StatusKind.debt: Icons.account_balance_wallet_rounded,
    StatusKind.technical: Icons.network_check_rounded,
    StatusKind.suspended: Icons.pause_circle_rounded,
  };

  static const _label = <StatusKind, String>{
    StatusKind.active: 'ساري',
    StatusKind.nearEnd: 'قرب الانتهاء',
    StatusKind.expired: 'منتهي',
    StatusKind.debt: 'مدين',
    StatusKind.technical: 'تنبيه فني',
    StatusKind.suspended: 'مقطوع إدارياً',
  };

  static double _ratio(Color a, Color b) {
    final x = a.computeLuminance(), y = b.computeLuminance();
    final hi = x > y ? x : y, lo = x > y ? y : x;
    return (hi + .05) / (lo + .05);
  }

  static IconData iconOf(StatusKind k) => _icon[k]!;
  static String labelOf(StatusKind k) => _label[k]!;

  /// خلفية الحالة فوق سطح الثيم؛ [elevated] أقوى قليلاً لمناطق التمييز.
  static StatusTone of(ColorScheme cs, StatusKind kind, {double boost = 1}) {
    final dark = cs.brightness == Brightness.dark;
    final base = _base[kind]!;
    final bg = Color.alphaBlend(
        base.withOpacity(((dark ? .22 : .10) * boost).clamp(0.0, .5)),
        cs.surface);
    final text = dark ? _darkText[kind]! : base;
    var fg = AppTheme.legible(text, bg);
    if (_ratio(fg, bg) < 4.5) fg = cs.onSurface; // احتياط نادر: نص الثيم نفسه
    final bar = dark ? _darkText[kind]!.withOpacity(.9) : base;
    return StatusTone(kind, fg, bg, bar, _icon[kind]!, _label[kind]!);
  }

  /// لون حالة الاتصال: أخضر متصل، رمادي غير متصل (مع نص وأيقونة دائماً).
  static StatusTone connection(ColorScheme cs, {required bool online}) =>
      of(cs, online ? StatusKind.active : StatusKind.suspended);
}

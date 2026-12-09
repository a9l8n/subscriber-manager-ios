import '../widgets/fx.dart';
import 'semantic_colors.dart';
import 'package:flutter/material.dart';
import 'package:google_fonts/google_fonts.dart';

/// ثيمان مريحان للعين: «ورق دافئ» (فاتح) و«زمردي زجاجي» (داكن).
/// بدون أسود حاد أو أبيض ساطع، وتباين معتدل.
class ThemePalette {
  final String id, name;
  final Color bg, surface, outline, primary, onPrimary, text, muted, tile;
  const ThemePalette(this.id, this.name, this.bg, this.surface, this.outline,
      this.primary, this.onPrimary, this.text, this.muted, this.tile);
}

class AppTheme {
  static const palettes = <ThemePalette>[
    ThemePalette('midnight', 'منتصف الليل', Color(0xFF0B1220), Color(0xFF141D31),
        Color(0xFF223049), Color(0xFF5B8CFF), Color(0xFF07122B),
        Color(0xFFE8EEFB), Color(0xFF9FB0CF), Color(0xFF1B2742)),
    ThemePalette('emerald', 'زمردي', Color(0xFF0B1A17), Color(0xFF12302A),
        Color(0xFF2A5148), Color(0xFF2FD39A), Color(0xFF04201A),
        Color(0xFFE6F4EF), Color(0xFF8DB8AB), Color(0xFF17403A)),
    ThemePalette('violet', 'بنفسجي', Color(0xFF120E1F), Color(0xFF1B1530),
        Color(0xFF30264F), Color(0xFF8E6BFF), Color(0xFF120A2B),
        Color(0xFFEEE9FB), Color(0xFFB3A6D6), Color(0xFF261D45)),
    ThemePalette('graphite', 'فحمي', Color(0xFF0E0F12), Color(0xFF181A1F),
        Color(0xFF2A2D35), Color(0xFF9AA7BD), Color(0xFF0E1118),
        Color(0xFFECEEF2), Color(0xFFA3A8B1), Color(0xFF23262D)),
    ThemePalette('sunset', 'غروب', Color(0xFF1A100E), Color(0xFF2A1A16),
        Color(0xFF4A2E26), Color(0xFFFF8A4C), Color(0xFF2B1005),
        Color(0xFFFBEDE6), Color(0xFFD0A898), Color(0xFF3A241D)),
    ThemePalette('rose', 'وردي', Color(0xFF1C0F17), Color(0xFF2B1624),
        Color(0xFF4A2640), Color(0xFFFF6FA8), Color(0xFF2D0A1B),
        Color(0xFFFBE8F1), Color(0xFFD3A3BC), Color(0xFF3B2032)),
  ];

  /// اللوحات الفاتحة المقابلة للست الداكنة (اعتمدها المالك في V8): لكل ثيم
  /// خلفية وإطار ونص ولون أساسي بهويته، على سطح أبيض نظيف.
  static const lightPalettes = <String, ThemePalette>{
    'midnight': ThemePalette('midnight', 'منتصف الليل', Color(0xFFF3F6FF),
        Color(0xFFFFFFFF), Color(0xFFD5DEF3), Color(0xFF2F5FD8),
        Color(0xFFFFFFFF), Color(0xFF0F1A33), Color(0xFF4F5F80), Color(0xFFE6ECFB)),
    'emerald': ThemePalette('emerald', 'زمردي', Color(0xFFF1F9F6),
        Color(0xFFFFFFFF), Color(0xFFCFE6DD), Color(0xFF0B7F5C),
        Color(0xFFFFFFFF), Color(0xFF0B2A22), Color(0xFF47685D), Color(0xFFDDF0E8)),
    'violet': ThemePalette('violet', 'بنفسجي', Color(0xFFF6F3FF),
        Color(0xFFFFFFFF), Color(0xFFDDD3F5), Color(0xFF6440DC),
        Color(0xFFFFFFFF), Color(0xFF1F1540), Color(0xFF5B5078), Color(0xFFE9E2FA)),
    'graphite': ThemePalette('graphite', 'فحمي', Color(0xFFF4F5F7),
        Color(0xFFFFFFFF), Color(0xFFD9DCE2), Color(0xFF47566F),
        Color(0xFFFFFFFF), Color(0xFF16181D), Color(0xFF555B66), Color(0xFFE6E8EC)),
    'sunset': ThemePalette('sunset', 'غروب', Color(0xFFFFF6F0),
        Color(0xFFFFFFFF), Color(0xFFF2D9CB), Color(0xFFB84A12),
        Color(0xFFFFFFFF), Color(0xFF3A1A0C), Color(0xFF7A5442), Color(0xFFFBE7DA)),
    'rose': ThemePalette('rose', 'وردي', Color(0xFFFFF3F8),
        Color(0xFFFFFFFF), Color(0xFFF3D0E0), Color(0xFFB92A68),
        Color(0xFFFFFFFF), Color(0xFF3D1028), Color(0xFF7A4A62), Color(0xFFFBE1EC)),
  };

  static ThemePalette lightPaletteById(Object? id) =>
      lightPalettes['$id'] ?? lightPalettes['midnight']!;

  /// ألوان رئيسية مخصصة (قيم ARGB)
  static const accents = <int>[
    0xFF5B8CFF, 0xFF2FD39A, 0xFF8E6BFF, 0xFFFF8A4C, 0xFFFF6FA8, 0xFF22D3EE,
    0xFFF5C542,
  ];

  static ThemePalette paletteById(Object? id) => palettes.firstWhere(
      (p) => p.id == id,
      orElse: () => palettes.first);

  static Color? _accent(Object? v) => v is int ? Color(v) : null;

  static double _contrast(Color a, Color b) {
    final x = a.computeLuminance(), y = b.computeLuminance();
    final hi = x > y ? x : y, lo = x > y ? y : x;
    return (hi + .05) / (lo + .05);
  }

  /// يضبط اللون الرئيسي ليكون مقروءًا على الخلفية (تباين ≥ min) مع الحفاظ على درجته.
  static Color _fit(Color c, Color bg, {required bool lighten, double min = 4.5}) {
    var h = HSLColor.fromColor(c);
    for (var i = 0; i < 40 && _contrast(h.toColor(), bg) < min; i++) {
      final l = (h.lightness + (lighten ? .02 : -.02)).clamp(0.0, 1.0);
      h = h.withLightness(l);
    }
    return h.toColor();
  }

  /// لون نص/رقم دلالي (اتصال، انتهاء، دين) مقروء فوق [bg] بأي ثيم:
  /// يحافظ على الدرجة ويعدّل الإضاءة فقط حتى يبلغ التباين [min].
  static Color legible(Color c, Color bg, {double min = 4.5}) {
    if (_contrast(c, bg) >= min) return c;
    final lighten = bg.computeLuminance() < .4;
    return _fit(c, bg, lighten: lighten, min: min);
  }

  static Color _on(Color c) =>
      _contrast(c, Colors.white) >= 3.0
          ? Colors.white
          : const Color(0xFF10172A);

  /// مخطط الألوان فقط (بلا خطوط) — يستعمله الاختبار دون جلب خطوط من الشبكة.
  static ColorScheme darkScheme(Object? id, Object? accent) =>
      darkFor(id, accent, schemeOnly: true).colorScheme;
  static ColorScheme lightScheme(Object? accent, {Object? id}) =>
      lightFor(accent, id: id, schemeOnly: true).colorScheme;

  static ThemeData darkFor(Object? id, Object? accent,
      {bool schemeOnly = false}) {
    final p = paletteById(id);
    final a = _fit(_accent(accent) ?? p.primary, p.surface, lighten: true);
    return _build(
      schemeOnly: schemeOnly,
      brightness: Brightness.dark,
      primary: a,
      onPrimary: _on(a),
      background: p.bg,
      surface: p.surface,
      outline: p.outline,
      text: p.text,
    );
  }

  /// الفاتح: [id] يختار اللوحة الفاتحة المقابلة للثيم؛ بدونه يبقى السلوك القديم.
  static ThemeData lightFor(Object? accent,
      {Object? id, bool schemeOnly = false}) {
    if (id != null) {
      final p = lightPaletteById(id);
      final a = _fit(_accent(accent) ?? p.primary, p.surface, lighten: false);
      return _build(
        schemeOnly: schemeOnly,
        brightness: Brightness.light,
        primary: a,
        onPrimary: _on(a),
        background: p.bg,
        surface: p.surface,
        outline: p.outline,
        text: p.text,
      );
    }
    final base = _accent(accent) ?? const Color(0xFF2F6BE8);
    const white = Color(0xFFFFFFFF);
    final a = _fit(base, white, lighten: false, min: 4.5);
    // خلفية محايدة مشبّعة قليلًا بلون الثيم حتى لا يحصل تنافر
    final bg = Color.alphaBlend(a.withOpacity(.045), const Color(0xFFF7F8FB));
    final outline = Color.alphaBlend(a.withOpacity(.12), const Color(0xFFE4E7EE));
    return _build(
      schemeOnly: schemeOnly,
      brightness: Brightness.light,
      primary: a,
      onPrimary: _on(a),
      background: bg,
      surface: white,
      outline: outline,
      text: const Color(0xFF1B2133),
    );
  }

  static const seed = Color(0xFF2F7D6B);
  // ألوان حالة المشترك
  static const active = Color(0xFF2E9E6B);
  static const nearEnd = Color(0xFFD9922B);
  static const expired = Color(0xFFCB4F46);

  static ThemeData light = _build(
    brightness: Brightness.light,
    primary: const Color(0xFF2F6BE8),
    onPrimary: const Color(0xFFFFFFFF),
    background: const Color(0xFFF6F0FB),
    surface: const Color(0xFFFFFFFF),
    outline: const Color(0xFFE6DCF2),
    text: const Color(0xFF1F2340),
  );

  // «منتصف الليل»: خلفية كحلية عميقة وأسطح زرقاء رمادية، بلون أساسي أزرق
  // يطابق أزرار التطبيق، والأخضر محفوظ لحالة «فعّال» والواصل فقط.
  static ThemeData dark = _build(
    brightness: Brightness.dark,
    primary: const Color(0xFF5B8CFF),
    onPrimary: const Color(0xFF07122B),
    background: const Color(0xFF0B1220),
    surface: const Color(0xFF141D31),
    outline: const Color(0xFF223049),
    text: const Color(0xFFE8EEFB),
  );

  static ThemeData _build({
    bool schemeOnly = false,
    required Brightness brightness,
    required Color primary,
    required Color onPrimary,
    required Color background,
    required Color surface,
    required Color outline,
    required Color text,
  }) {
    final base = ColorScheme.fromSeed(seedColor: primary, brightness: brightness);
    final scheme = base.copyWith(
      primary: primary,
      onPrimary: onPrimary,
      surface: surface,
      onSurface: text,
      outline: outline,
      outlineVariant: outline,
    );
    final themed = ThemeData(
      useMaterial3: true,
      pageTransitionsTheme: const PageTransitionsTheme(builders: {
        TargetPlatform.android: SoftPageTransitions(),
        TargetPlatform.iOS: SoftPageTransitions(),
        TargetPlatform.windows: SoftPageTransitions(),
        TargetPlatform.macOS: SoftPageTransitions(),
      }),
      colorScheme: scheme,
      scaffoldBackgroundColor: background,
      canvasColor: background,
      dividerColor: outline,
      appBarTheme: AppBarTheme(
        backgroundColor: background,
        foregroundColor: text,
        elevation: 0,
        scrolledUnderElevation: 0,
      ),
      cardTheme: CardThemeData(
        color: surface,
        elevation: 0,
        margin: EdgeInsets.zero,
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(22),
          side: BorderSide(color: outline),
        ),
      ),
      dialogTheme: DialogThemeData(
        backgroundColor: surface,
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(24)),
      ),
      navigationBarTheme: NavigationBarThemeData(
        backgroundColor: surface,
        indicatorColor: primary.withOpacity(0.18),
      ),
      filledButtonTheme: FilledButtonThemeData(
        style: FilledButton.styleFrom(
          shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(16)),
        ),
      ),
    );
    final withExt = themed.copyWith(
        extensions: <ThemeExtension<dynamic>>[SemanticColors.from(scheme)]);
    if (schemeOnly) return withExt;
    return withExt.copyWith(
      textTheme: GoogleFonts.cairoTextTheme(themed.textTheme),
      primaryTextTheme: GoogleFonts.cairoTextTheme(themed.primaryTextTheme),
    );
  }
}

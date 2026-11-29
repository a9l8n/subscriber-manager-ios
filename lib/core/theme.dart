import '../widgets/fx.dart';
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

  /// ألوان رئيسية مخصصة (قيم ARGB)
  static const accents = <int>[
    0xFF5B8CFF, 0xFF2FD39A, 0xFF8E6BFF, 0xFFFF8A4C, 0xFFFF6FA8, 0xFF22D3EE,
    0xFFF5C542,
  ];

  static ThemePalette paletteById(Object? id) => palettes.firstWhere(
      (p) => p.id == id,
      orElse: () => palettes.first);

  static Color? _accent(Object? v) => v is int ? Color(v) : null;

  static ThemeData darkFor(Object? id, Object? accent) {
    final p = paletteById(id);
    final a = _accent(accent) ?? p.primary;
    return _build(
      brightness: Brightness.dark,
      primary: a,
      onPrimary: a.computeLuminance() > .4 ? p.onPrimary : Colors.white,
      background: p.bg,
      surface: p.surface,
      outline: p.outline,
      text: p.text,
    );
  }

  static ThemeData lightFor(Object? accent) {
    final a = _accent(accent);
    if (a == null) return light;
    return _build(
      brightness: Brightness.light,
      primary: a,
      onPrimary: a.computeLuminance() > .5 ? const Color(0xFF1F2340) : Colors.white,
      background: const Color(0xFFF6F0FB),
      surface: const Color(0xFFFFFFFF),
      outline: const Color(0xFFE6DCF2),
      text: const Color(0xFF1F2340),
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
    return themed.copyWith(
      textTheme: GoogleFonts.cairoTextTheme(themed.textTheme),
      primaryTextTheme: GoogleFonts.cairoTextTheme(themed.primaryTextTheme),
    );
  }
}

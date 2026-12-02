import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:wakeel_app/core/status_palette.dart';
import 'package:wakeel_app/core/theme.dart';
import 'package:wakeel_app/services/smart/smart_engine.dart';

double _ratio(Color a, Color b) {
  final x = a.computeLuminance(), y = b.computeLuminance();
  final hi = x > y ? x : y, lo = x > y ? y : x;
  return (hi + .05) / (lo + .05);
}

Map<String, ColorScheme> _buildSchemes() {
  return <String, ColorScheme>{
    for (final p in AppTheme.palettes)
      for (final a in <int?>[null, ...AppTheme.accents])
        'dark ${p.id} ${a ?? 'auto'}': AppTheme.darkScheme(p.id, a),
    for (final a in <int?>[null, ...AppTheme.accents])
      'light ${a ?? 'auto'}': AppTheme.lightScheme(a),
  };
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late Map<String, ColorScheme> schemes;
  setUpAll(() => schemes = _buildSchemes());

  test('نص كل حالة مقروء (≥ 4.5) فوق خلفيتها في كل الثيمات وألوان التمييز', () {
    for (final e in schemes.entries) {
      for (final k in StatusKind.values) {
        final t = StatusPalette.of(e.value, k);
        expect(_ratio(t.fg, t.bg), greaterThanOrEqualTo(4.5),
            reason: '${e.key} / ${k.name}');
      }
    }
  });

  test('لكل حالة أيقونة ونص (اللون وحده لا يدل على الحالة)', () {
    final cs = AppTheme.darkScheme('midnight', null);
    final seen = <IconData>{};
    for (final k in StatusKind.values) {
      final t = StatusPalette.of(cs, k);
      expect(t.label, isNotEmpty);
      seen.add(t.icon);
    }
    expect(seen.length, StatusKind.values.length);
  });

  test('خلفيات الحالات متمايزة عن بعضها داخل الثيم الواحد', () {
    final cs = AppTheme.darkScheme('graphite', null);
    final bgs = {
      for (final k in StatusKind.values) StatusPalette.of(cs, k).bg.toARGB32()
    };
    expect(bgs.length, StatusKind.values.length);
  });
}

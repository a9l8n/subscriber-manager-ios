// الألوان الدلالية مربوطة بالثيم: موجودة كـ ThemeExtension في الثيمات الستة (داكن) والفاتح
// مع كل الألوان الرئيسية، مقروءة فوق السطح، ومتمايزة (لا تضيع دلالة جيد/تنبيه/سيئ ولا تحميل/رفع).
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:wakeel_app/core/semantic_colors.dart';
import 'package:wakeel_app/core/theme.dart';

double _contrast(Color a, Color b) {
  final x = a.computeLuminance(), y = b.computeLuminance();
  final hi = x > y ? x : y, lo = x > y ? y : x;
  return (hi + .05) / (lo + .05);
}

void _check(ThemeData t, String label) {
  final s = t.extension<SemanticColors>();
  expect(s, isNotNull, reason: '$label: الامتداد غير مسجّل');
  final surf = t.colorScheme.surface;
  for (final (name, c) in [('ok', s!.ok), ('warn', s.warn), ('bad', s.bad), ('info', s.info), ('debt', s.debt)]) {
    expect(_contrast(c, surf), greaterThanOrEqualTo(4.5), reason: '$label $name');
  }
  for (final (name, c) in [('download', s.download), ('upload', s.upload)]) {
    expect(_contrast(c, surf), greaterThanOrEqualTo(3), reason: '$label $name');
  }
  final tones = {s.ok.value, s.warn.value, s.bad.value};
  expect(tones.length, 3, reason: '$label: جيد/تنبيه/سيئ لازم تختلف');
  expect(s.download.value == s.upload.value, isFalse, reason: '$label: التحميل والرفع لازم يختلفان');
}

void main() {
  final accents = <Object?>[null, ...AppTheme.accents];
  for (final p in AppTheme.palettes) {
    test('داكن: ${p.name}', () {
      for (final a in accents) {
        _check(AppTheme.darkFor(p.id, a, schemeOnly: true), '${p.id}/$a');
      }
    });
  }
  test('فاتح: كل الألوان الرئيسية', () {
    for (final a in accents) {
      _check(AppTheme.lightFor(a, schemeOnly: true), 'light/$a');
    }
  });
  test('احتياط: of() يحسب الألوان إن غاب الامتداد', () {
    final cs = ColorScheme.fromSeed(seedColor: Colors.teal);
    final s = SemanticColors.from(cs);
    expect(_contrast(s.ok, cs.surface), greaterThanOrEqualTo(4.5));
  });
}

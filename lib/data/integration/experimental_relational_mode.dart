/// علم الميزة التجريبية للبنية العلائقية.
///
/// - معطّل افتراضياً: لا يتغيّر أي سلوك في التطبيق.
/// - يُفعَّل فقط ببناء صريح: `--dart-define=EXPERIMENTAL_RELATIONAL=true`.
/// - لا يوجد مفتاح إعدادات يُفعّله وقت التشغيل (لا تجاوز صامت).
/// - تفعيله لا يسمح بأي تحويل إنتاجي: بوابة الجاهزية تبقى fail-closed.
class ExperimentalRelationalMode {
  const ExperimentalRelationalMode({this.enabled = buildEnabled});

  static const String buildFlagName = 'EXPERIMENTAL_RELATIONAL';
  static const bool buildEnabled =
      bool.fromEnvironment(buildFlagName, defaultValue: false);

  final bool enabled;

  /// الوضع الافتراضي في التطبيق (معطّل ما لم يُبنَ بالعلم).
  static const ExperimentalRelationalMode current = ExperimentalRelationalMode();

  void ensureEnabled() {
    if (!enabled) {
      throw StateError(
          'الوضع العلائقي التجريبي معطّل (افتراضي). لا يُفعَّل من الإعدادات.');
    }
  }
}

/// Basic eligibility shared by subscriber views and scheduled rules.
/// Delivery rules add freshness, consent and deduplication checks separately.
abstract final class ReminderEligibility {
  static bool expiry({required bool expired, required bool nearEnd}) =>
      !expired && nearEnd;

  static bool debt(double remaining, {double minimum = 0}) =>
      remaining.isFinite && remaining > 0 && remaining >= minimum;
}

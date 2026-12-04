/// A missing expiry or a stale source cannot authorize changing a service.
const debtServiceExceptions = 'debtServiceExceptions';
const debtServiceStops = 'debtServiceStops';
const debtServicePending = 'debtServicePending';

abstract final class DebtServicePolicy {
  static bool exempt(Object? entry, DateTime now) {
    if (entry is! Map || '${entry['reason'] ?? ''}'.trim().isEmpty)
      return false;
    if (entry['until'] == null) return true;
    final until = DateTime.tryParse('${entry['until']}');
    return until != null && now.isBefore(until);
  }

  static bool canChange({
    required DateTime now,
    required DateTime? expiry,
    required bool? suspended,
    required bool resume,
    required bool stoppedForDebt,
    required bool exempted,
    required double remaining,
  }) {
    if (expiry == null || !expiry.isAfter(now) || suspended == null)
      return false;
    return resume
        ? suspended && stoppedForDebt
        : !suspended && !exempted && remaining.isFinite && remaining > 0;
  }
}

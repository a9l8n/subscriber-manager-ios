import 'package:flutter_test/flutter_test.dart';
import 'package:wakeel_app/services/messaging/operation_delivery.dart';
import 'package:wakeel_app/services/smart/debt_service_policy.dart';

void main() {
  test(
      'manual preference explicitly chooses the phone or gateway; legacy off still suppresses the phone',
      () {
    expect(operationDelivery({}), OperationDelivery.legacy);
    expect(opensPhoneForOperation({'whatsappMode': 'off'}), false);
    expect(opensPhoneForOperation({'mobileManualMessaging': true}), true);
    expect(operationDelivery({'mobileManualMessaging': false}),
        OperationDelivery.gateway);
    expect(opensPhoneForOperation({'mobileManualMessaging': false}), false);
  });

  test(
      'debt control denies unknown service status and refuses unproven bulk resumes',
      () {
    final now = DateTime.utc(2026, 12, 4);
    bool allows(
            {bool? suspended = false,
            bool resume = false,
            bool proven = false,
            bool exempted = false,
            double debt = 5000}) =>
        DebtServicePolicy.canChange(
            now: now,
            expiry: now.add(const Duration(days: 1)),
            suspended: suspended,
            resume: resume,
            stoppedForDebt: proven,
            exempted: exempted,
            remaining: debt);
    expect(allows(), true);
    expect(allows(exempted: true), false);
    expect(allows(debt: 0), false);
    expect(allows(suspended: null), false);
    expect(allows(suspended: true), false);
    expect(allows(suspended: true, resume: true), false);
    expect(allows(suspended: true, resume: true, proven: true), true);
    expect(
        DebtServicePolicy.exempt(
            {'reason': 'متابعة', 'until': now.toIso8601String()}, now),
        false);
    expect(DebtServicePolicy.exempt({'reason': 'مستثنى'}, now), true);
  });
}

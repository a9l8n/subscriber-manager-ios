import 'package:wakeel_app/data/operations/financial_operation_service.dart';
import 'package:wakeel_app/data/write/financial_write_session.dart';

/// بوابة خارجية وهمية: تعدّ النداءات وتنفّذ السلوك المطلوب.
class FakeGateway implements ExternalGateway {
  FakeGateway(this.handler);
  final Future<Map<String, dynamic>> Function(ExternalRequest) handler;
  int calls = 0;
  @override
  Future<Map<String, dynamic>> send(ExternalRequest request) {
    calls++;
    return handler(request);
  }
}

OperationRequest paymentRequest(
  String opId,
  double amount, {
  String? card,
  String? businessKey,
  String subjectId = 'S1',
}) =>
    OperationRequest(
      opId: opId,
      kind: 'payment',
      subjectId: subjectId,
      amount: amount,
      businessKey: businessKey,
      payload: {
        'fundingAccount': 'cash',
        'occurredAt': '2026-01-10T10:00:00+03:00',
        if (card != null) 'cardNumber': card,
      },
    );

Future<Map<String, dynamic>> applyPayment(
  FinancialWriteSession session, {
  required String opId,
  required double amount,
  String subscriberId = 'S1',
}) async {
  await session.ledger.insertEntry(
    rowUid: '$opId:tx',
    opId: opId,
    type: 'income',
    amount: amount,
    subscriberId: subscriberId,
    fundingAccount: 'cash',
  );
  return {'rowUid': '$opId:tx'};
}

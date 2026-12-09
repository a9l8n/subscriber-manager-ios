import 'central_api_client.dart';
import 'central_reachability.dart';

/// المالية عبر السيرفر المركزي.
///
/// كل كتابة تمر عبر [CentralReachability.requireOnline] أولاً: لا تُنفَّذ عملية
/// مالية محلياً عند انقطاع السيرفر، ولا يُخترع صندوق موازٍ.
class FinanceApi {
  FinanceApi(this.client, {this.reachability});

  final CentralApiClient client;
  final CentralReachability? reachability;

  /// [month] بصيغة yyyy-MM؛ غيابه = الشهر الحالي على السيرفر.
  Future<Map<String, dynamic>> summary({String? month}) =>
      client.get('/api/v1/finance/summary',
          query: {if (month != null) 'month': month});

  Future<Map<String, dynamic>> debts({int limit = 100, int offset = 0}) =>
      client.get('/api/v1/finance/debts',
          query: {'limit': '$limit', 'offset': '$offset'});

  Future<Map<String, dynamic>> owner() => client.get('/api/v1/finance/owner');

  /// المدينون الحاليون من مخزني الدين معاً (`debts` أعلاه صفوف الترحيل فقط).
  Future<Map<String, dynamic>> debtors() =>
      client.get('/api/v1/finance/debtors');

  Future<Map<String, dynamic>> promises() =>
      client.get('/api/v1/finance/promises');

  /// [date] بصيغة yyyy-MM-dd، وفارغ يلغي الوعد.
  Future<Map<String, dynamic>> setPromise(String subscriberId, String? date,
      {String name = '', required String idempotencyKey}) {
    reachability?.requireOnline();
    return client.put(
        '/api/v1/finance/promises/${Uri.encodeComponent(subscriberId)}',
        body: {'date': date, 'name': name},
        idempotencyKey: idempotencyKey);
  }

  Future<Map<String, dynamic>> voidOwnerEntry(String id, String reason,
          {required String idempotencyKey}) =>
      _write('/api/v1/finance/owner-entries/${Uri.encodeComponent(id)}/void',
          {'reason': reason}, idempotencyKey);

  Future<Map<String, dynamic>> settleCredit(String customerId, num amount,
          {required String idempotencyKey}) =>
      _write('/api/v1/finance/credit-settlements',
          {'customerId': customerId, 'amount': amount}, idempotencyKey);

  /// الدورة المفتوحة، أو دورة مقفولة ببدايتها [from].
  Future<Map<String, dynamic>> cycle({String? from}) => client
      .get('/api/v1/finance/cycle', query: {if (from != null) 'from': from});

  Future<Map<String, dynamic>> cycles() => client.get('/api/v1/finance/cycles');

  Future<Map<String, dynamic>> closedCycle(String id) =>
      client.get('/api/v1/finance/cycles/${Uri.encodeComponent(id)}');

  /// [body]: ‏`expectedFrom` من المعاينة، `ownerDue`، `ownerPaid`، `note`.
  Future<Map<String, dynamic>> closeCycle(Map<String, Object?> body,
          {required String idempotencyKey}) =>
      _write('/api/v1/finance/cycles/close', body, idempotencyKey);

  Future<Map<String, dynamic>> operations(
          {String? subscriberId,
          String? kind,
          int limit = 50,
          int offset = 0}) =>
      client.get('/api/v1/finance/operations', query: {
        if (subscriberId != null) 'subscriberId': subscriberId,
        if (kind != null) 'kind': kind,
        'limit': '$limit',
        'offset': '$offset',
      });

  Future<Map<String, dynamic>> payment(Map<String, Object?> body,
          {required String idempotencyKey}) =>
      _write('/api/v1/finance/payments', body, idempotencyKey);

  Future<Map<String, dynamic>> charge(Map<String, Object?> body,
          {required String idempotencyKey}) =>
      _write('/api/v1/finance/charges', body, idempotencyKey);

  Future<Map<String, dynamic>> activation(Map<String, Object?> body,
          {required String idempotencyKey}) =>
      _write('/api/v1/finance/activations', body, idempotencyKey);

  Future<Map<String, dynamic>> expense(Map<String, Object?> body,
          {required String idempotencyKey}) =>
      _write('/api/v1/finance/expenses', body, idempotencyKey);

  Future<Map<String, dynamic>> rebate(Map<String, Object?> body,
          {required String idempotencyKey}) =>
      _write('/api/v1/finance/rebates', body, idempotencyKey);

  Future<Map<String, dynamic>> ownerEntry(Map<String, Object?> body,
          {required String idempotencyKey}) =>
      _write('/api/v1/finance/owner-entries', body, idempotencyKey);

  Future<Map<String, dynamic>> ownerSettlement(Map<String, Object?> body,
          {required String idempotencyKey}) =>
      _write('/api/v1/finance/owner-settlements', body, idempotencyKey);

  Future<Map<String, dynamic>> archivedDebtCollection(
          Map<String, Object?> body,
          {required String idempotencyKey}) =>
      _write('/api/v1/finance/archived-debt-collections', body, idempotencyKey);

  Future<Map<String, dynamic>> reversal(Map<String, Object?> body,
          {required String idempotencyKey}) =>
      _write('/api/v1/finance/reversals', body, idempotencyKey);

  Future<Map<String, dynamic>> _write(
      String path, Map<String, Object?> body, String idempotencyKey) async {
    await reachability?.requireOnline();
    return client.post(path, body: body, idempotencyKey: idempotencyKey);
  }
}

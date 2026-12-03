import 'gateway_client.dart';
import 'gateway_models.dart';

/// تخزين الـ Outbox (التطبيق يحفظه محلياً؛ الاختبارات بالذاكرة).
abstract class OutboxStore {
  Future<List<Map<String, dynamic>>> load();
  Future<void> save(List<Map<String, dynamic>> ops);
}

class MemoryOutboxStore implements OutboxStore {
  List<Map<String, dynamic>> ops = [];
  @override
  Future<List<Map<String, dynamic>>> load() async =>
      [for (final o in ops) Map<String, dynamic>.from(o)];
  @override
  Future<void> save(List<Map<String, dynamic>> v) async =>
      ops = [for (final o in v) Map<String, dynamic>.from(o)];
}

class FlushReport {
  final int done, remaining, rejected;
  final GatewayError? stoppedBy;
  const FlushReport(this.done, this.remaining, this.rejected, this.stoppedBy);
}

/// صندوق صادر محلي: يحفظ طلبات الإرسال والإلغاء والمزامنة عند انقطاع السيرفر ويرسلها بالترتيب لاحقاً.
/// - لكل عملية معرّف ثابت (إرسال = مفتاح منع التكرار، إلغاء = requestId، مزامنة = batchId):
///   إضافة نفس المعرّف مرتين لا تكرر شيئاً، وإعادة الإرسال آمنة لأن السيرفر يتعرّف على المعرّف.
/// - الترتيب محفوظ (FIFO): إلغاء بعد تسديد لا يسبقه إرسال أقدم ولا يتأخر عنه.
/// - لا يتحوّل للإرسال اليدوي أبداً عند الفشل.
class Outbox {
  final OutboxStore store;
  Outbox(this.store);

  Future<bool> _add(Map<String, dynamic> op) async {
    final ops = await store.load();
    if (ops.any((o) => o['id'] == op['id'])) return false;
    ops.add(op);
    await store.save(ops);
    return true;
  }

  Future<bool> addEnqueue(OutgoingMessage m) => _add(
      {'id': 'enq:${m.idempotencyKey}', 'kind': 'enqueue', 'message': m.toJson()});

  Future<bool> addCancel({
    required String requestId,
    required String subscriberId,
    required List<String> eventTypes,
    required String reason,
    String? sourceOpId,
  }) =>
      _add({
        'id': 'cancel:$requestId',
        'kind': 'cancel',
        'requestId': requestId,
        'subscriberId': subscriberId,
        'eventTypes': eventTypes,
        'reason': reason,
        if (sourceOpId != null) 'sourceOpId': sourceOpId,
      });

  Future<bool> addSync(String batchId, List<SubscriberSnapshot> changes) => _add({
        'id': 'sync:$batchId',
        'kind': 'sync',
        'batchId': batchId,
        'changes': [for (final c in changes) c.toJson()],
      });

  Future<List<Map<String, dynamic>>> pending() async =>
      (await store.load()).where((o) => o['rejected'] != true).toList();

  Future<List<Map<String, dynamic>>> rejected() async =>
      (await store.load()).where((o) => o['rejected'] == true).toList();

  /// يرسل بالترتيب. يتوقف عند الانقطاع/المصادقة/الإيقاف ويحتفظ بالباقي.
  /// عملية رفضها السيرفر نهائياً (بيانات غير صالحة أو تعارض) تُعلَّم «مرفوضة» للمراجعة ولا تُعاد تلقائياً.
  /// [onConflicts]: تعارضات مراجعات المزامنة (السيرفر عنده مراجعة أحدث) — يعالجها مُرسل المزامنة.
  Future<FlushReport> flush(GatewayClient c,
      {void Function(List<SyncConflict>)? onConflicts}) async {
    var ops = await store.load();
    var done = 0, rejected = 0;
    GatewayError? stop;
    for (final op in List.of(ops)) {
      if (op['rejected'] == true) continue;
      try {
        switch (op['kind']) {
          case 'enqueue':
            await c.enqueue([
              OutgoingMessage.fromJson(Map<String, dynamic>.from(op['message'] as Map))
            ]);
          case 'cancel':
            await c.cancelFor(
              requestId: '${op['requestId']}',
              subscriberId: '${op['subscriberId']}',
              eventTypes: [for (final e in op['eventTypes'] as List) '$e'],
              reason: '${op['reason']}',
              sourceOpId: op['sourceOpId']?.toString(),
            );
          case 'sync':
            final r = await c.syncSubscribersRaw('${op['batchId']}',
                [for (final e in op['changes'] as List) Map<String, dynamic>.from(e as Map)]);
            if (r.conflicts.isNotEmpty) onConflicts?.call(r.conflicts);
        }
        ops.removeWhere((o) => o['id'] == op['id']);
        done++;
      } on GatewayInvalid catch (e) {
        op['rejected'] = true;
        op['error'] = e.message;
        rejected++;
      } on GatewayConflict catch (e) {
        op['rejected'] = true;
        op['error'] = e.message;
        rejected++;
      } on GatewayError catch (e) {
        stop = e; // انقطاع/مصادقة/إيقاف/جلسة: نحتفظ بالباقي بالترتيب
        break;
      }
      await store.save(ops);
    }
    await store.save(ops);
    return FlushReport(
        done, ops.where((o) => o['rejected'] != true).length, rejected, stop);
  }
}

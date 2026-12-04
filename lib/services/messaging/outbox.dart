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

  /// رسائل انتهت صلاحيتها وهي بالصندوق: انشالت وما انرسلت (subscriberId, eventType, eventId).
  final List<Map<String, dynamic>> expired;
  const FlushReport(this.done, this.remaining, this.rejected, this.stoppedBy,
      {this.expired = const []});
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

  /// إلغاء رسائل مشترك. يحذف أيضاً طلبات الإرسال المطابقة التي ما زالت بالصندوق ولم تصل للسيرفر،
  /// لأن الإلغاء يُنفَّذ قبل الإرسال بالأولوية فلا يجوز أن تصل بعده وتُرسل.
  Future<bool> addCancel({
    required String requestId,
    required String subscriberId,
    required List<String> eventTypes,
    required String reason,
    String? sourceOpId,
  }) async {
    final ops = await store.load();
    final before = ops.length;
    ops.removeWhere((o) {
      if (o['kind'] != 'enqueue' || o['rejected'] == true) return false;
      final m = o['message'] as Map;
      return m['subscriberId'] == subscriberId && eventTypes.contains(m['eventType']);
    });
    if (ops.length != before) await store.save(ops);
    return _add({
        'id': 'cancel:$requestId',
        'kind': 'cancel',
        'requestId': requestId,
        'subscriberId': subscriberId,
        'eventTypes': eventTypes,
        'reason': reason,
        if (sourceOpId != null) 'sourceOpId': sourceOpId,
      });
  }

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

  /// الأولوية: الإلغاء والمزامنة (ومنها إيقاف المراسلات والموافقة) أولاً بترتيبها، ثم طلبات الإرسال.
  /// فلا تسبق رسالةٌ قديمة إلغاءً أو تحديثاً لاحقاً لنفس المشترك.
  /// الإيقاف الطارئ أو انقطاع جلسة واتساب يوقف طلبات الإرسال فقط؛ الإلغاء والمزامنة تستمر.
  /// الانقطاع أو رفض المصادقة يوقف كل شيء ويحتفظ بالباقي.
  /// الرفض النهائي (بيانات غير صالحة/تعارض) يُعلَّم «مرفوض» للمراجعة ولا يُعاد تلقائياً.
  /// [onConflicts]: تعارضات مراجعات المزامنة — تُحل بـ [resolveConflict] لا برفع الرقم عشوائياً.
  /// [sends] = false (الإيقاف الطارئ): تنفَّذ عمليات الإلغاء والمزامنة فقط وتبقى الرسائل بالصندوق.
  Future<FlushReport> flush(GatewayClient c,
      {void Function(List<SyncConflict>)? onConflicts, void Function(SyncResult)? onSync, bool sends = true, DateTime? now, bool Function(OutgoingMessage)? canSend}) async {
    final ops = await store.load();
    // رسالة انتهت صلاحيتها قبل ما توصل السيرفر ما تنرسل أبداً (ولا تتحول يدوي)
    final expired = <Map<String, dynamic>>[];
    if (now != null) {
      ops.removeWhere((o) {
        if (o['kind'] != 'enqueue' || o['rejected'] == true) return false;
        final m = o['message'] as Map;
        final exp = DateTime.tryParse('${m['expiresAt']}');
        if (exp == null || exp.isAfter(now)) return false;
        expired.add({
          'subscriberId': m['subscriberId'],
          'eventType': m['eventType'],
          'eventId': m['eventId'],
        });
        return true;
      });
      if (expired.isNotEmpty) await store.save(ops);
    }
    var done = 0, rejected = 0;
    GatewayError? stop;
    final control = ops.where((o) => o['kind'] != 'enqueue' && o['rejected'] != true).toList();
    final sendOps = ops.where((o) => o['kind'] == 'enqueue' && o['rejected'] != true).toList();
    OutgoingMessage messageOf(Map<String, dynamic> op) =>
        OutgoingMessage.fromJson(Map<String, dynamic>.from(op['message'] as Map));
    bool allowed(Map<String, dynamic> op) => canSend?.call(messageOf(op)) ?? true;

    Future<void> run(Map<String, dynamic> op) async {
      try {
        switch (op['kind']) {
          case 'enqueue':
            if (!allowed(op)) return;
            await c.enqueue([messageOf(op)]);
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
            onSync?.call(r);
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
      }
      await store.save(ops);
    }

    try {
      for (final op in control) {
        await run(op);
      }
      // الإرسال بدفعات حتى 200 (مو طلب لكل رسالة). إذا انرفضت دفعة (بيانات/تعارض) نعيد رسائلها
      // واحدة واحدة حتى يتعلّم المرفوض فقط ويمشي الباقي.
      final todo = sends ? sendOps : const <Map<String, dynamic>>[];
      for (var i = 0; i < todo.length; i += 200) {
        final batch = todo
            .sublist(i, i + 200 > todo.length ? todo.length : i + 200)
            .where(allowed)
            .toList();
        if (batch.isEmpty) continue;
        try {
          try {
            await c.enqueue([
              for (final op in batch) messageOf(op)
            ]);
            final ids = {for (final op in batch) op['id']};
            ops.removeWhere((o) => ids.contains(o['id']));
            done += batch.length;
            await store.save(ops);
          } on GatewayInvalid {
            if (batch.length == 1) rethrow;
            for (final op in batch) {
              await run(op);
            }
          } on GatewayConflict {
            if (batch.length == 1) rethrow;
            for (final op in batch) {
              await run(op);
            }
          }
        } on GatewayInvalid catch (e) {
          batch.single['rejected'] = true;
          batch.single['error'] = e.message;
          rejected++;
          await store.save(ops);
        } on GatewayConflict catch (e) {
          batch.single['rejected'] = true;
          batch.single['error'] = e.message;
          rejected++;
          await store.save(ops);
        } on GatewayPaused catch (e) {
          stop = e; // الإرسال موقوف: نترك الرسائل بالصندوق، والتحكم انتهى أصلاً
          break;
        } on GatewayWaUnavailable catch (e) {
          stop = e;
          break;
        }
      }
    } on GatewayError catch (e) {
      stop = e; // انقطاع/مصادقة: نحتفظ بالباقي
    }
    await store.save(ops);
    return FlushReport(
        done, ops.where((o) => o['rejected'] != true).length, rejected, stop,
        expired: expired);
  }
}

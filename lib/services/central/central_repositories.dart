import 'central_api_client.dart';
import 'central_read_cache.dart';
import 'central_reachability.dart';
import 'central_session.dart';
import 'finance_api.dart';
import 'inventory_api.dart';
import 'messaging_api.dart';
import 'subscribers_api.dart';

/// حزمة واحدة لكل اتصال التطبيق بالسيرفر المركزي:
/// الجلسة، حارس الاتصال، ومستودعات النطاقات. الواجهات الأصلية لا تتغيّر؛
/// الشاشات تُربط لاحقاً بالتصاميم المعتمدة.
class CentralRepositories {
  CentralRepositories({
    required this.client,
    required this.store,
    CentralReachability? reachability,
    this.cache,
  }) : reachability = reachability ?? CentralReachability(client) {
    session = CentralSessionService(
        client: client, store: store, onSessionChanged: cache?.clear);
    // انتهاء رمز الجلسة (12 ساعة) لا يطلب من المستخدم شيئاً: تجديد صامت بسرّ الجهاز.
    client.sessionRenewer = () async => (await session.renew()) != null;
    subscribers = SubscribersApi(client);
    finance = FinanceApi(client, reachability: this.reachability);
    inventory = InventoryApi(client, reachability: this.reachability);
    messaging = MessagingApi(client);
  }

  final CentralApiClient client;
  final CentralSessionStore store;
  final CentralReachability reachability;

  /// اختياري؛ للعرض عند انقطاع السيرفر فقط.
  final CentralReadCache? cache;

  late final CentralSessionService session;
  late final SubscribersApi subscribers;
  late final FinanceApi finance;
  late final InventoryApi inventory;
  late final MessagingApi messaging;
}

import 'package:sqflite/sqflite.dart';

import '../api_server.dart';
import '../clock.dart';
import '../wa_dispatcher.dart';
import '../wa_gateway.dart';
import 'audit_correction_routes.dart';
import 'backup_routes.dart';
import 'cycle_routes.dart';
import 'dispatch_routes.dart';
import 'domain_support.dart';
import 'external_activation_routes.dart';
import 'finance_routes.dart';
import 'inventory_routes.dart';
import 'messaging_routes.dart';
import 'push_routes.dart';
import 'reminder_routes.dart';
import 'settings_routes.dart';
import 'state_routes.dart';
import 'subscriber_routes.dart';
import 'wa_dispatch_routes.dart';
import 'workbench_routes.dart';

/// كل مسارات النطاق (CS2) على نفس اتصال القاعدة والساعة اللذين يملكهما السيرفر.
///
/// [primary] يعبّر عن دور هذه الحاسبة: الاحتياطي يقرأ ويعالج النسخ لكنه لا يرسل
/// واتساب ولا يتحول لكاتب إلا بتحويل يدوي بعد إثبات عزل الرئيسي.
List<ApiRoute> centralDomainRoutes(
  Database db, {
  Clock? clock,
  WaGateway? gateway,
  WaDispatcher? dispatcher,
  bool primary = true,
}) {
  final services = DomainServices(
    db: db,
    clock: clock ?? systemClock,
    gateway: gateway,
    dispatcher: dispatcher,
    primary: primary,
  );
  return [
    ...subscriberRoutes(services),
    ...financeRoutes(services),
    ...cycleRoutes(services),
    ...stateRoutes(services),
    ...workbenchRoutes(services),
    ...externalActivationRoutes(services),
    ...auditCorrectionRoutes(services),
    ...messagingRoutes(services),
    ...waDispatchRoutes(services),
    ...reminderRoutes(services),
    ...dispatchRoutes(services),
    ...inventoryRoutes(services),
    ...settingsRoutes(services),
    ...backupRoutes(services),
    ...pushRoutes(services),
  ];
}

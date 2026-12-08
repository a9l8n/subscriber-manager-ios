import 'package:sqflite/sqflite.dart';

import '../api_server.dart';
import '../clock.dart';
import 'audit_correction_routes.dart';
import 'backup_routes.dart';
import 'domain_support.dart';
import 'finance_routes.dart';
import 'messaging_routes.dart';
import 'settings_routes.dart';
import 'subscriber_routes.dart';

/// كل مسارات النطاق (CS2) على نفس اتصال القاعدة والساعة اللذين يملكهما السيرفر.
List<ApiRoute> centralDomainRoutes(Database db, {Clock? clock}) {
  final services = DomainServices(db: db, clock: clock ?? systemClock);
  return [
    ...subscriberRoutes(services),
    ...financeRoutes(services),
    ...auditCorrectionRoutes(services),
    ...messagingRoutes(services),
    ...settingsRoutes(services),
    ...backupRoutes(services),
  ];
}

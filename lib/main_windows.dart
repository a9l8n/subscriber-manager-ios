import 'data/crypto/key_manager.dart';
import 'data/crypto/server_database_encryption.dart';
import 'server/role_control.dart';
import 'dart:io';

import 'package:path_provider/path_provider.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

import 'data/backup/startup_recovery.dart';
import 'data/db/database.dart';
import 'main.dart' as app;
import 'server/agent_identity.dart';
import 'server/app_server.dart';
import 'server/clock.dart';
import 'server/domain/domain_routes.dart';
import 'server/ftth_portal_authenticator.dart';
import 'server/wa_dispatcher.dart';
import 'server/wa_gateway.dart';

/// السيرفر المركزي المضمّن في هذه العملية (null إذا لم يُفعَّل أو فشل).
///
/// يبقى مرجعاً عاماً كي لا يُجمع أثناء عمر التطبيق. استمراره بعد إغلاق الواجهة
/// يحتاج تشغيله كخدمة Windows منفصلة — لم يُنفَّذ بعد (CS8 المتبقي).
AppServerBootstrap? centralServer;

/// خدمة الجدولة الخلفية للواتساب (معطّلة افتراضياً حتى تُفعَّل صراحةً).
WaDispatcher? centralDispatcher;

/// دخول السيرفر المضمَّن يستعمل `FtthApi` الحقيقي بجلسة معزولة لكل محاولة،
/// فلا يمس جلسة التطبيق المفتوحة ولا بياناتها المحفوظة.
class _DeferredPortalAuthenticator implements PortalAuthenticator {
  @override
  Future<AgentIdentity> authenticate({
    required String username,
    required String password,
  }) =>
      FtthApiPortalAuthenticator(
        newSession: FtthPortalSession.isolated,
        identityResolver:
            agentNameFromField(Platform.environment[agentNameFieldVariable]),
      ).authenticate(username: username, password: password);
}

/// مدخل نسخة الويندوز: قاعدة البيانات عبر sqflite_common_ffi (يضيف سكربت البناء
/// الحزمتين sqflite_common_ffi و sqlite3_flutter_libs وقت البناء فقط).
Future<void> main() async {
  sqfliteFfiInit();
  databaseFactory = databaseFactoryFfi;
  final dir = await getApplicationSupportDirectory();
  await databaseFactoryFfi.setDatabasesPath(dir.path);
  // بوابة الاسترداد قبل أي فتح عادي للقاعدة العلائقية: حالة غير مستقرة
  // (journal غير محسوم/سجل تالف) تُوقف البدء بدل فتح قاعدة مختلطة.
  final relationalPath = await WakeelDatabase.defaultPath();
  await DatabaseStartupRecovery.runIfNeeded(targetPath: relationalPath);

  // السيرفر المركزي معطّل افتراضياً: يُفعَّل صراحةً حتى لا تصبح أي حاسبة
  // سيرفراً صامتاً (Split Brain). الاستماع loopback فقط حتى تأهيل TLS.
  const centralServerEnabled = bool.fromEnvironment('MILANO_CENTRAL_SERVER');
  if (centralServerEnabled) {
    try {
      final role =
          (Platform.environment['MILANO_SERVER_ROLE'] ?? 'primary').trim();
      final primary = role != 'backup';
      final gatewayConfig =
          WaGatewayConfig.fromEnvironment(Platform.environment);
      final gateway =
          gatewayConfig == null ? null : ConnectWaGateway(gatewayConfig);
      centralServer = await AppServerBootstrap.start(
        databasePath: relationalPath,
        encryption: ServerDatabaseEncryption(
          keys: DatabaseKeyService(const SecureStorageKeyManager(
              keyName: ServerDatabaseEncryption.keyName)),
        ),
        portalAuthenticator: _DeferredPortalAuthenticator(),
        domainRoutes: (db, clock) => centralDomainRoutes(db,
            clock: clock, gateway: gateway, primary: primary),
      );
      centralDispatcher = WaDispatcher(
        db: centralServer!.database,
        clock: systemClock,
        gateway: gateway,
        primary: primary,
        mayWrite: () async => (await ServerRoleController(
                    db: centralServer!.database,
                    instanceId: await ServerRoleController.machineIdFor(
                        relationalPath),
                    now: systemClock)
                .read())
            .writable,
      );
      await centralDispatcher!.start();
    } catch (_) {
      // لا يمنع فتح الواجهة؛ الحالة ستظهر في لوحة إدارة السيرفر عند اكتمالها.
    }
  }

  await app.main();
}

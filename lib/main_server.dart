import 'dart:async';
import 'dart:io';

import 'package:flutter/widgets.dart';
import 'package:path_provider/path_provider.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

import 'data/db/database.dart';
import 'server/app_server.dart';
import 'server/domain/domain_routes.dart';
import 'server/ftth_portal_authenticator.dart';
import 'server/role_control.dart';
import 'server/server_cli.dart';
import 'server/tls.dart';
import 'server/wa_dispatcher.dart';
import 'server/wa_gateway.dart';
import 'services/ftth_api.dart';

/// مقبض رفيع حول السيرفر المضمّن في هذه العملية.
class _BootstrapHandle implements ServerCliHandle {
  _BootstrapHandle(this._bootstrap, this._dispatcher);

  final AppServerBootstrap _bootstrap;
  final WaDispatcher? _dispatcher;

  @override
  int get port => _bootstrap.port;

  @override
  String get host => _bootstrap.baseUri.host;

  @override
  Future<void> stop() async {
    // إيقاف الجدولة قبل إغلاق القاعدة حتى لا تكتب دورة جارية بعد الإغلاق.
    await _dispatcher?.stop();
    await _bootstrap.stop();
  }
}

/// ينتظر أول إشارة إيقاف متاحة على المنصة.
Future<void> _shutdownSignal() async {
  final signals = <Future<ProcessSignal>>[ProcessSignal.sigint.watch().first];
  if (!Platform.isWindows) {
    signals.add(ProcessSignal.sigterm.watch().first);
  }
  await Future.any(signals);
}

/// مدخل وضع السيرفر بلا واجهة (CS8): نفس الـAPI المركزي بلا نافذة.
///
/// - يبقى مستقلاً عن دورة حياة الواجهة، وهذا هو الجزء الممكن بلا منصة بناء
///   Windows مولّدة. تسجيله كخدمة Windows حقيقية يحتاج مضيف خدمة أصلياً
///   (انظر docs/WINDOWS_SERVICE.md).
/// - الاستماع افتراضياً على loopback؛ أي عنوان آخر يتطلب `--allow-lan` وTLS
///   معاً (شهادة ومفتاح PEM). لا يوجد مسار بلا تحقق.
/// - لا يحفظ بيانات دخول هنا: `FtthApi` نفسه هو المسار المعتمد للدخول.
Future<void> main(List<String> args) async {
  WidgetsFlutterBinding.ensureInitialized();
  sqfliteFfiInit();
  databaseFactory = databaseFactoryFfi;
  final support = await getApplicationSupportDirectory();
  await databaseFactoryFfi.setDatabasesPath(support.path);
  final defaultDatabasePath = await WakeelDatabase.defaultPath();

  WaDispatcher? dispatcherRef;
  final code = await runServerCli(
    args: args,
    defaultDatabasePath: defaultDatabasePath,
    start: (config) async {
      final password = Platform.environment['MILANO_TLS_KEY_PASSWORD'];
      final tls = config.tlsConfigured
          ? await ServerTlsConfig.fromPemFiles(
              certificatePath: config.tlsCertificatePath!,
              privateKeyPath: config.tlsPrivateKeyPath!,
              privateKeyPassword:
                  (password == null || password.isEmpty) ? null : password,
            )
          : null;
      final machineId =
          await ServerRoleController.machineIdFor(config.databasePath);
      final bootstrap = await AppServerBootstrap.start(
        databasePath: config.databasePath,
        portalAuthenticator: FtthApiPortalAuthenticator(
          session: FtthPortalSession(FtthApi()),
        ),
        bindAddress: config.bindAddress,
        allowLan: config.allowLan,
        port: config.port,
        tls: tls,
        serverRole: config.serverRole,
        domainRoutes: (db, clock) {
          final gatewayConfig =
              WaGatewayConfig.fromEnvironment(Platform.environment);
          final gateway =
              gatewayConfig == null ? null : ConnectWaGateway(gatewayConfig);
          final role = ServerRoleController(
              db: db, instanceId: machineId, now: clock);
          final dispatcher = WaDispatcher(
            db: db,
            clock: clock,
            gateway: gateway,
            primary: config.isPrimary,
            mayWrite: () async => (await role.read()).writable,
          );
          dispatcherRef = dispatcher;
          return centralDomainRoutes(db,
              clock: clock,
              gateway: gateway,
              dispatcher: dispatcher,
              primary: config.isPrimary);
        },
      );
      // يبدأ بعد تشغيل الـAPI: يستصلح العالق من انهيار سابق ثم يجدول دورياً
      // (معطّل منطقياً حتى يُفعَّل صراحةً من الإعدادات أو مسار التحكم).
      await dispatcherRef?.start();
      return _BootstrapHandle(bootstrap, dispatcherRef);
    },
    shutdown: _shutdownSignal(),
  );
  exit(code);
}

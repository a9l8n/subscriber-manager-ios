import 'dart:io';

import 'agent_identity.dart';
import 'api_server.dart';
import 'server_runtime.dart';

/// تعريض الـAPI للشبكة مرفوض قبل تأهيل TLS وهوية السيرفر.
class NetworkExposureBlockedException implements Exception {
  const NetworkExposureBlockedException(this.message);

  final String message;

  @override
  String toString() => 'NetworkExposureBlockedException: $message';
}

/// تشغيل السيرفر المركزي من داخل التطبيق:
///
/// - الاستماع افتراضياً على loopback فقط (لا شبكة، لا بيانات دخول حقيقية عبر الشبكة).
/// - أي عنوان غير loopback يُرفض حتى يُؤهَّل TLS والتحقق من هوية السيرفر؛
///   عندها فقط يُستبدل هذا الحارس بمسار مؤمّن مختبَر.
/// - يملك السيرفر القاعدة العلائقية طوال حياته عبر قفل `MilanoServerRuntime`؛
///   الواجهة لا تفتحها بالتوازي.
class AppServerBootstrap {
  AppServerBootstrap._(this.runtime);

  final MilanoServerRuntime runtime;

  bool get isRunning => runtime.isRunning;
  int get port => runtime.port;
  Uri get baseUri => runtime.baseUri;

  static Future<AppServerBootstrap> start({
    required String databasePath,
    required PortalAuthenticator portalAuthenticator,
    InternetAddress? bindAddress,
    int port = MilanoServerRuntime.defaultPort,
    bool allowLan = false,
    bool runStartupRecovery = true,
    ExtraRoutesFactory? domainRoutes,
  }) async {
    final address = bindAddress ?? InternetAddress.loopbackIPv4;
    if (!address.isLoopback) {
      if (!allowLan) {
        throw const NetworkExposureBlockedException(
            'تعريض الـAPI للشبكة يتطلب موافقة صريحة');
      }
      throw const NetworkExposureBlockedException(
        'تعريض الـAPI لشبكة LAN/Tailscale يتطلب TLS والتحقق من هوية السيرفر — '
        'غير مؤهلة بعد. يبقى الاستماع على loopback فقط.',
      );
    }
    final runtime = await MilanoServerRuntime.start(
      databasePath: databasePath,
      portalAuthenticator: portalAuthenticator,
      bindAddress: address,
      port: port,
      runStartupRecovery: runStartupRecovery,
      domainRoutes: domainRoutes,
    );
    return AppServerBootstrap._(runtime);
  }

  Future<void> stop() => runtime.stop();
}

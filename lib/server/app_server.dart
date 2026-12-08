import 'dart:io';

import 'package:sqflite/sqflite.dart';

import '../data/crypto/server_database_encryption.dart';

import 'agent_identity.dart';
import 'api_server.dart';
import 'server_runtime.dart';
import 'tls.dart';

/// تعريض الـAPI للشبكة مرفوض قبل تأهيل TLS وهوية السيرفر.
class NetworkExposureBlockedException implements Exception {
  const NetworkExposureBlockedException(this.message);

  final String message;

  @override
  String toString() => 'NetworkExposureBlockedException: $message';
}

/// حارس واحد للاستماع: loopback مسموح دائماً. أي عنوان آخر يحتاج موافقة
/// صريحة **و**TLS مؤهلاً؛ لا يوجد مسار يسمح بشبكة بلا TLS.
void ensureBindingAllowed(
  InternetAddress address, {
  required bool allowLan,
  required bool tlsConfigured,
}) {
  if (address.isLoopback) return;
  if (!allowLan) {
    throw const NetworkExposureBlockedException(
        'تعريض الـAPI للشبكة يتطلب موافقة صريحة');
  }
  if (!tlsConfigured) {
    throw const NetworkExposureBlockedException(
        'تعريض الـAPI لشبكة LAN/Tailscale يتطلب TLS والتحقق من هوية السيرفر');
  }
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
  Database get database => runtime.database;

  static Future<AppServerBootstrap> start({
    required String databasePath,
    required PortalAuthenticator portalAuthenticator,
    InternetAddress? bindAddress,
    int port = MilanoServerRuntime.defaultPort,
    bool allowLan = false,
    bool runStartupRecovery = true,
    ServerTlsConfig? tls,
    ExtraRoutesFactory? domainRoutes,
    String? serverRole,
    ServerDatabaseEncryption? encryption,
  }) async {
    final address = bindAddress ?? InternetAddress.loopbackIPv4;
    ensureBindingAllowed(address,
        allowLan: allowLan, tlsConfigured: tls != null);
    final runtime = await MilanoServerRuntime.start(
      databasePath: databasePath,
      portalAuthenticator: portalAuthenticator,
      bindAddress: address,
      port: port,
      runStartupRecovery: runStartupRecovery,
      tls: tls,
      domainRoutes: domainRoutes,
      serverRole: serverRole,
      encryption: encryption,
    );
    return AppServerBootstrap._(runtime);
  }

  Future<void> stop() => runtime.stop();
}

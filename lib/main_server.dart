import 'dart:async';
import 'dart:io';

import 'package:flutter/widgets.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:path_provider/path_provider.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

import 'data/crypto/key_manager.dart';
import 'data/crypto/server_database_encryption.dart';
import 'data/db/database.dart';
import 'server/app_server.dart';
import 'server/background_monitor.dart';
import 'server/domain/domain_routes.dart';
import 'server/drive_backup_provider.dart';
import 'server/ftth_portal_authenticator.dart';
import 'server/portal_sync.dart';
import 'server/push/fcm_sender.dart';
import 'server/push/push_service.dart';
import 'server/role_control.dart';
import 'server/server_backups.dart';
import 'server/server_cli.dart';
import 'server/server_import.dart';
import 'server/server_restore.dart';
import 'server/tls.dart';
import 'server/wa_dispatcher.dart';
import 'server/reminder_generator.dart';
import 'server/wa_gateway.dart';
import 'services/ftth_api.dart';

/// عبارة النسخة اليومية: محمية بحساب Windows نفسه الذي يحمي مفتاح القاعدة.
const _backupPassphraseStore = FlutterSecureStorage();
const _backupPassphraseKey = 'milanoServerBackupPassphraseV1';

/// تفعيل النسخة اليومية أو إيقافها؛ العبارة من البيئة ولا تُطبع.
Future<int> _configureBackupPassphrase(ServerCliConfig config) async {
  try {
    if (config.clearBackupPassphrase) {
      await _backupPassphraseStore.delete(key: _backupPassphraseKey);
      stdout.writeln('أُوقفت النسخة اليومية ومُسحت العبارة.');
      return 0;
    }
    final passphrase = Platform.environment['MILANO_BACKUP_PASSPHRASE'] ?? '';
    if (passphrase.length < 12 || passphrase.length > 1024) {
      stdout.writeln('عيّن MILANO_BACKUP_PASSPHRASE بطول 12 حرفاً على الأقل');
      return 64;
    }
    await _backupPassphraseStore.write(
        key: _backupPassphraseKey, value: passphrase);
    stdout.writeln('فُعّلت النسخة اليومية. احفظ العبارة خارج هذه الحاسبة.');
    return 0;
  } catch (error) {
    stdout.writeln('تعذّر حفظ إعداد النسخة: ${error.runtimeType}');
    return 1;
  }
}

/// مقبض رفيع حول السيرفر المضمّن في هذه العملية.
class _BootstrapHandle implements ServerCliHandle {
  _BootstrapHandle(this._bootstrap, this._dispatcher, this._monitor);

  final AppServerBootstrap _bootstrap;
  final WaDispatcher? _dispatcher;
  final BackgroundMonitor? _monitor;

  @override
  int get port => _bootstrap.port;

  @override
  String get host => _bootstrap.baseUri.host;

  @override
  Future<void> stop() async {
    // إيقاف الجدولة قبل إغلاق القاعدة حتى لا تكتب دورة جارية بعد الإغلاق.
    await _dispatcher?.stop();
    await _monitor?.stop();
    await _bootstrap.stop();
  }
}

/// ينتظر أول إشارة إيقاف متاحة على المنصة.
Future<void> _shutdownSignal(String? stopFile) async {
  final signals = <Future<Object?>>[
    ProcessSignal.sigint.watch().first,
    if (stopFile != null) waitForStopFile(stopFile),
  ];
  if (!Platform.isWindows) {
    signals.add(ProcessSignal.sigterm.watch().first);
  }
  await Future.any(signals);
}

/// ترقية طارئة والسيرفر متوقف؛ تمسك قفل السيرفر نفسه.
Future<int> _promoteAfterIsolation(
    ServerCliConfig config, ServerDatabaseEncryption encryption) async {
  try {
    final lock = await File('${config.databasePath}.server.lock')
        .open(mode: FileMode.write);
    try {
      await lock.lock(FileLock.exclusive);
      final db = await encryption.open(config.databasePath);
      try {
        final state = await ServerRoleController(
          db: db.db,
          instanceId:
              await ServerRoleController.machineIdFor(config.databasePath),
        ).promoteAfterIsolation(
            reason: config.reason!, primaryIsolationConfirmed: true);
        stdout.writeln('تمت الترقية؛ الجيل ${state.epoch}.');
        stdout.writeln('لا تشغّل الرئيسي القديم إلا بدور احتياطي (--role backup).');
        return 0;
      } finally {
        await db.close();
      }
    } finally {
      await lock.close();
    }
  } catch (error) {
    stdout.writeln('فشلت الترقية: ${error.runtimeType}');
    return 1;
  }
}

/// استعادة لمرة واحدة والسيرفر متوقف؛ العبارة من البيئة ولا تُطبع.
Future<int> _restoreBackup(
    ServerCliConfig config, ServerDatabaseEncryption encryption) async {
  try {
    final passphrase = Platform.environment['MILANO_BACKUP_PASSPHRASE'] ?? '';
    if (passphrase.isEmpty) {
      stdout.writeln('عيّن MILANO_BACKUP_PASSPHRASE في بيئة التشغيل');
      return 64;
    }
    final lock = await File('${config.databasePath}.server.lock')
        .open(mode: FileMode.write);
    try {
      await lock.lock(FileLock.exclusive);
      final result = await ServerRestore(encryption: encryption).run(
        databasePath: config.databasePath,
        envelopeJson: await File(config.restoreBackupPath!).readAsString(),
        passphrase: passphrase,
        agentId: config.restoreAgent,
        allowOlder: config.allowOlderBackup,
        allowLegacyPayload: config.allowLegacyPayload,
      );
      stdout.writeln('تمت الاستعادة؛ رسائل للمراجعة: ${result.heldMessages}.');
      if (result.standby) {
        stdout.writeln('هذه الحاسبة الآن احتياطية ولا تكتب حتى ترقية صريحة.');
      }
      return 0;
    } finally {
      await lock.close();
    }
  } on ServerRestoreRefused catch (error) {
    stdout.writeln('رُفضت الاستعادة: ${error.code}');
    return 1;
  } catch (error) {
    stdout.writeln('فشلت الاستعادة: ${error.runtimeType}');
    return 1;
  }
}

/// نقل بيانات التطبيق القديم والسيرفر متوقف؛ الناتج أعداد فقط.
Future<int> _importLegacy(
    ServerCliConfig config, ServerDatabaseEncryption encryption) async {
  try {
    final lock = await File('${config.databasePath}.server.lock')
        .open(mode: FileMode.write);
    try {
      await lock.lock(FileLock.exclusive);
      final result = await ServerImport(encryption: encryption).run(
        sourcePath: config.importLegacyPath!,
        databasePath: config.databasePath,
        milanoJsonPath: config.milanoJsonPath,
        apply: config.confirmImport,
      );
      for (final entry in result.counts.entries) {
        stdout.writeln('${entry.key}: ${entry.value}');
      }
      stdout.writeln('تحذيرات: ${result.warnings}');
      if (!result.applied) {
        stdout.writeln('فحص فقط، لم يُكتب شيء. للتنفيذ أضف --confirm-import.');
      } else if (result.alreadyImported) {
        stdout.writeln('هذا المصدر منقول مسبقاً؛ لم تتكرر أي حركة.');
      } else {
        stdout.writeln('تم النقل؛ رسائل للمراجعة: ${result.heldMessages}.');
      }
      return 0;
    } finally {
      await lock.close();
    }
  } on ServerImportRefused catch (error) {
    stdout.writeln('رُفض النقل: ${error.code}');
    return 1;
  } catch (error) {
    stdout.writeln('فشل النقل: ${error.runtimeType}');
    return 1;
  }
}

/// ترحيل لمرة واحدة والسيرفر متوقف؛ يمسك قفل السيرفر نفسه طوال العملية.
Future<int> _encryptDatabase(List<String> args, String defaultDatabasePath,
    ServerDatabaseEncryption encryption) async {
  try {
    final command =
        parseServerCli(args, defaultDatabasePath: defaultDatabasePath);
    if (command is! ServerCliRun) {
      stdout.writeln(serverCliUsage);
      return 0;
    }
    final config = command.config;
    final lock = await File('${config.databasePath}.server.lock')
        .open(mode: FileMode.write);
    try {
      await lock.lock(FileLock.exclusive);
      final result = await encryption.encrypt(config.databasePath,
          discardPlaintext: config.discardPlaintext);
      stdout.writeln('تم تشفير القاعدة (${result.tableCounts.length} جدول)');
      if (result.plaintextCopyPath != null) {
        stdout.writeln(
            'تنبيه: الأصل النصي باقٍ بجوار القاعدة للرجوع؛ احذفه بعد التأكد');
      }
      return 0;
    } finally {
      await lock.close();
    }
  } on ServerCliUsageException catch (error) {
    stdout.writeln(error.message);
    return 64;
  } catch (error) {
    stdout.writeln('تعذّر تشفير القاعدة: ${error.runtimeType}');
    return 1;
  }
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

  // مفتاح القاعدة محمي بحساب Windows المشغِّل (DPAPI) ولا يُطبع ولا يُمرَّر
  // كوسيط. القاعدة النصية لا تُشغَّل إطلاقاً من هذا المدخل.
  final encryption = ServerDatabaseEncryption(
    keys: DatabaseKeyService(const SecureStorageKeyManager(
        keyName: ServerDatabaseEncryption.keyName)),
  );
  if (args.contains('--encrypt-database')) {
    exit(await _encryptDatabase(args, defaultDatabasePath, encryption));
  }

  final ServerCliCommand parsed;
  try {
    parsed = parseServerCli(args, defaultDatabasePath: defaultDatabasePath);
  } on ServerCliUsageException catch (error) {
    stdout.writeln('${error.message}\n\n$serverCliUsage');
    exit(64);
  }
  final config = parsed is ServerCliRun ? parsed.config : null;
  if (config != null && config.promoteAfterIsolation) {
    exit(await _promoteAfterIsolation(config, encryption));
  }
  if (config?.restoreBackupPath != null) {
    exit(await _restoreBackup(config!, encryption));
  }
  if (config?.importLegacyPath != null) {
    exit(await _importLegacy(config!, encryption));
  }
  if (config != null &&
      (config.setBackupPassphrase || config.clearBackupPassphrase)) {
    exit(await _configureBackupPassphrase(config));
  }
  final stopFile = config?.stopFilePath;

  // نفس العميل للدخول وللمزامنة: المزامنة تستعمل الجلسة المحفوظة بعد دخول الوكيل.
  final ftth = FtthApi();

  WaDispatcher? dispatcherRef;
  BackgroundMonitor? monitorRef;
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
      // اعتماد اختياري من ملفات على السيرفر؛ بدونه لا إرسال ولا رفع. ملف
      // معيّن وغير صالح يوقف البدء بدل أن يُتجاهل بصمت.
      final fcm = await FcmSender.fromEnvironment(Platform.environment);
      final drive =
          await DriveBackupProvider.fromEnvironment(Platform.environment);
      final agentName =
          agentNameFromField(Platform.environment[agentNameFieldVariable]);
      final machineId =
          await ServerRoleController.machineIdFor(config.databasePath);
      final bootstrap = await AppServerBootstrap.start(
        databasePath: config.databasePath,
        portalAuthenticator: FtthApiPortalAuthenticator(
          // كل محاولة دخول بجلسة معزولة؛ العميل المشترك (للمزامنة) لا
          // يستلم إلا بيانات وكيل قبله السيرفر.
          newSession: FtthPortalSession.isolated,
          identityResolver: agentName,
          onAccepted: (verified, username, password) => ftth.adoptSession(
              (verified as FtthPortalSession).api, username, password),
        ),
        bindAddress: config.bindAddress,
        allowLan: config.allowLan,
        port: config.port,
        tls: tls,
        serverRole: config.serverRole,
        encryption: encryption,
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
          // بلا اعتماد FCM: الأحداث تُحفظ بالطابور ولا يُرسل شيء.
          monitorRef = BackgroundMonitor(
            db: db,
            clock: clock,
            push: PushService(db: db, clock: clock, sender: fcm),
            cloud: drive,
            portal: PortalSync(
                db: db, clock: clock, reader: FtthPortalReader(ftth)),
            reminders: ReminderGenerator(
              db: db,
              clock: clock,
              sync: gateway,
              primary: config.isPrimary,
              mayWrite: () async => (await role.read()).writable,
            ),
            backups: AutoBackup(
              db: db,
              clock: clock,
              passphrase: () =>
                  _backupPassphraseStore.read(key: _backupPassphraseKey),
              applyRetention: config.applyBackupRetention,
            ),
            primary: config.isPrimary,
            mayWrite: () async => (await role.read()).writable,
          );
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
      monitorRef?.start();
      return _BootstrapHandle(bootstrap, dispatcherRef, monitorRef);
    },
    shutdown: _shutdownSignal(stopFile),
  );
  exit(code);
}

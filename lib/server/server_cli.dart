import 'dart:io';

/// خطأ استخدام في أوامر تشغيل السيرفر: رسالة عربية آمنة بلا أي مسار أو سرّ.
class ServerCliUsageException implements Exception {
  const ServerCliUsageException(this.message);

  final String message;

  @override
  String toString() => 'ServerCliUsageException($message)';
}

/// إعداد تشغيل السيرفر بلا واجهة (وضع العملية الخلفية/الخدمة).
///
/// لا يحمل هذا الإعداد أي عنوان شبكة: الاستماع يبقى على loopback حتى تأهيل
/// TLS وهوية السيرفر (انظر `AppServerBootstrap`).
class ServerCliConfig {
  const ServerCliConfig({
    required this.databasePath,
    this.port = defaultPort,
    this.bindAddress,
    this.allowLan = false,
    this.tlsCertificatePath,
    this.tlsPrivateKeyPath,
    this.serverRole = 'primary',
    this.encryptDatabase = false,
    this.discardPlaintext = false,
    this.stopFilePath,
    this.promoteAfterIsolation = false,
    this.reason,
    this.restoreBackupPath,
    this.restoreAgent,
    this.allowOlderBackup = false,
    this.allowLegacyPayload = false,
    this.setBackupPassphrase = false,
    this.clearBackupPassphrase = false,
    this.applyBackupRetention = false,
    this.importLegacyPath,
    this.milanoJsonPath,
    this.confirmImport = false,
  });

  /// منفذ الـAPI المركزي الافتراضي (يطابق `MilanoServerRuntime.defaultPort`).
  static const int defaultPort = 4848;

  final String databasePath;
  final int port;

  /// عنوان الاستماع؛ null = loopback. أي عنوان آخر يتطلب [allowLan] وTLS.
  final InternetAddress? bindAddress;
  final bool allowLan;
  final String? tlsCertificatePath;
  final String? tlsPrivateKeyPath;

  /// `primary` (الكاتب الوحيد) أو `backup` (لا يرسل ولا يكتب حتى تحويل يدوي).
  final String serverRole;

  /// أمر لمرة واحدة: تشفير قاعدة نصية قائمة ثم الخروج.
  final bool encryptDatabase;
  final bool discardPlaintext;

  /// ظهور هذا الملف طلب إيقاف نظيف (يستعمله مضيف خدمة Windows).
  final String? stopFilePath;

  /// أمر طوارئ لمرة واحدة على الاحتياطي بعد عزل الرئيسي، مع [reason].
  final bool promoteAfterIsolation;
  final String? reason;

  /// أمر لمرة واحدة: استعادة نسخة إلى القاعدة المشفّرة والسيرفر متوقف.
  final String? restoreBackupPath;
  final String? restoreAgent;
  final bool allowOlderBackup;
  final bool allowLegacyPayload;

  /// أمران لمرة واحدة: حفظ عبارة النسخة التلقائية (من البيئة) أو مسحها.
  final bool setBackupPassphrase;
  final bool clearBackupPassphrase;

  /// تطبيق سياسة الاحتفاظ (حذف الأقدم) بعد كل نسخة تلقائية.
  final bool applyBackupRetention;

  /// أمر لمرة واحدة: نقل بيانات التطبيق القديم؛ بلا [confirmImport] فحص فقط.
  final String? importLegacyPath;
  final String? milanoJsonPath;
  final bool confirmImport;

  bool get isPrimary => serverRole == 'primary';

  bool get tlsConfigured =>
      tlsCertificatePath != null && tlsPrivateKeyPath != null;
}

/// أمر سطر الأوامر بعد التحليل: تشغيل أو مساعدة.
sealed class ServerCliCommand {
  const ServerCliCommand();
}

class ServerCliRun extends ServerCliCommand {
  const ServerCliRun(this.config);

  final ServerCliConfig config;
}

class ServerCliHelp extends ServerCliCommand {
  const ServerCliHelp();
}

/// نص الاستخدام (لا يذكر أي مسار حقيقي).
const String serverCliUsage = '''
تشغيل السيرفر المركزي بلا واجهة:

  milano_server --database <path> [--port <port>]
                [--bind <address> --allow-lan]
                [--tls-cert <pem> --tls-key <pem>]
                [--role primary|backup]
  milano_server --database <path> --encrypt-database [--discard-plaintext]
  milano_server --database <path> --promote-after-isolation
                --confirm-primary-isolated --reason <text>
  milano_server --database <path> --restore-backup <file> --confirm-restore
                [--agent <id>] [--allow-older] [--allow-legacy-payload]
  milano_server --set-backup-passphrase | --clear-backup-passphrase
  milano_server --database <path> --import-legacy <app db>
                [--milano-json <file>] [--confirm-import]
  milano_server --help

الخيارات:
  --database, --db   مسار قاعدة البيانات التشغيلية (أو MILANO_SERVER_DB)
  --port             منفذ الـAPI (افتراضي 4848)
  --bind             عنوان الاستماع (أو MILANO_SERVER_BIND)؛ الافتراضي loopback
  --allow-lan        موافقة صريحة على الاستماع لعناوين غير loopback
  --tls-cert         شهادة السيرفر PEM (أو MILANO_TLS_CERT)
  --tls-key          مفتاح السيرفر PEM (أو MILANO_TLS_KEY)
  --role             دور الحاسبة: primary (افتراضي) أو backup (أو MILANO_SERVER_ROLE)
  --encrypt-database ترحيل قاعدة نصية إلى مشفّرة ثم الخروج (السيرفر متوقف)
  --discard-plaintext حذف الأصل النصي بعد نجاح التحقق (وإلا يبقى للرجوع)
  --stop-file        ملف يطلب ظهوره إيقافاً نظيفاً (لمضيف الخدمة)
  --promote-after-isolation  ترقية طارئة للاحتياطي عند تعذّر رمز التحويل
  --confirm-primary-isolated تأكيد صريح أن الرئيسي مفصول فعلياً
  --reason           سبب الترقية (يُسجَّل)
  --restore-backup   استعادة نسخة إلى القاعدة المشفّرة والسيرفر متوقف؛
                     العبارة من MILANO_BACKUP_PASSPHRASE فقط
  --agent            معرّف حساب الوكيل (لقاعدة جديدة غير مرتبطة فقط)
  --allow-older      قبول نسخة أقدم من القاعدة الحالية صراحةً
  --set-backup-passphrase  تفعيل النسخة اليومية: يحفظ العبارة من
                     MILANO_BACKUP_PASSPHRASE في التخزين المحمي ثم يخرج
  --clear-backup-passphrase  إيقاف النسخة اليومية ثم الخروج
  --apply-backup-retention  حذف النسخ الزائدة (14 يومية/8 أسبوعية/12 شهرية)
                     بعد كل نسخة تلقائية؛ الافتراضي بلا حذف
  --allow-legacy-payload  قبول نسخة قديمة قاعدتها نصية داخل المغلف
  --import-legacy    فحص بيانات التطبيق القديم (قراءة فقط) والسيرفر متوقف
  --milano-json      ملف milano_connect.json القديم (اختياري مع النقل)
  --confirm-import   تنفيذ النقل فعلاً إلى القاعدة المشفّرة
  --help, -h         هذه المساعدة

ملاحظات:
  - أي عنوان غير loopback يتطلب --allow-lan وTLS معاً؛ لا اتصال غير آمن.
  - عبارة مفتاح الشهادة إن وُجدت تُقرأ من MILANO_TLS_KEY_PASSWORD فقط.
  - سيرفر واحد فقط لكل قاعدة بيانات (قفل ملف حصري).
  - الاحتياطي لا يرسل واتساب ولا يتحول لكاتب إلا بتحويل يدوي بعد إثبات عزل الرئيسي.
''';

/// يحلّل أوامر وضع السيرفر. لا يقرأ البيئة الحقيقية إلا عند عدم تمرير [environment].
ServerCliCommand parseServerCli(
  List<String> args, {
  required String defaultDatabasePath,
  Map<String, String>? environment,
}) {
  final env = environment ?? Platform.environment;
  String? database;
  int? port;
  InternetAddress? bindAddress;
  var allowLan = false;
  String? tlsCertificate;
  String? tlsPrivateKey;
  String? role;
  var help = false;
  var encryptDatabase = false;
  var discardPlaintext = false;
  String? stopFile;
  var promote = false;
  var isolationConfirmed = false;
  String? reason;
  String? restoreBackup;
  String? restoreAgent;
  var restoreConfirmed = false;
  var allowOlder = false;
  var allowLegacy = false;
  var setPassphrase = false;
  var clearPassphrase = false;
  var applyRetention = false;
  String? importLegacy;
  String? milanoJson;
  var importConfirmed = false;

  String valueAfter(int index, String option) {
    if (index + 1 >= args.length) {
      throw ServerCliUsageException('القيمة مفقودة بعد $option');
    }
    return args[index + 1];
  }

  InternetAddress parseBind(String raw) {
    final address = InternetAddress.tryParse(raw.trim());
    if (address == null) {
      throw ServerCliUsageException('عنوان استماع غير صالح: $raw');
    }
    return address;
  }

  for (var i = 0; i < args.length; i++) {
    final arg = args[i];
    switch (arg) {
      case '--database' || '--db':
        database = valueAfter(i, arg);
        i++;
      case '--port':
        final raw = valueAfter(i, arg);
        final parsed = int.tryParse(raw);
        if (parsed == null || parsed < 0 || parsed > 65535) {
          throw ServerCliUsageException('منفذ غير صالح: $raw');
        }
        port = parsed;
        i++;
      case '--bind':
        bindAddress = parseBind(valueAfter(i, arg));
        i++;
      case '--allow-lan':
        allowLan = true;
      case '--tls-cert':
        tlsCertificate = valueAfter(i, arg);
        i++;
      case '--tls-key':
        tlsPrivateKey = valueAfter(i, arg);
        i++;
      case '--role':
        role = valueAfter(i, arg);
        i++;
      case '--encrypt-database':
        encryptDatabase = true;
      case '--discard-plaintext':
        discardPlaintext = true;
      case '--stop-file':
        stopFile = valueAfter(i, arg);
        i++;
      case '--promote-after-isolation':
        promote = true;
      case '--confirm-primary-isolated':
        isolationConfirmed = true;
      case '--reason':
        reason = valueAfter(i, arg);
        i++;
      case '--restore-backup':
        restoreBackup = valueAfter(i, arg);
        i++;
      case '--confirm-restore':
        restoreConfirmed = true;
      case '--agent':
        restoreAgent = valueAfter(i, arg);
        i++;
      case '--allow-older':
        allowOlder = true;
      case '--allow-legacy-payload':
        allowLegacy = true;
      case '--set-backup-passphrase':
        setPassphrase = true;
      case '--clear-backup-passphrase':
        clearPassphrase = true;
      case '--apply-backup-retention':
        applyRetention = true;
      case '--import-legacy':
        importLegacy = valueAfter(i, arg);
        i++;
      case '--milano-json':
        milanoJson = valueAfter(i, arg);
        i++;
      case '--confirm-import':
        importConfirmed = true;
      case '--help' || '-h':
        help = true;
      default:
        throw ServerCliUsageException('وسيط غير معروف: $arg');
    }
  }

  if (help) return const ServerCliHelp();

  final path =
      (database ?? env['MILANO_SERVER_DB'] ?? defaultDatabasePath).trim();
  if (path.isEmpty) {
    throw const ServerCliUsageException(
        'مسار قاعدة البيانات مطلوب (--database أو MILANO_SERVER_DB)');
  }

  final envPortRaw = (env['MILANO_SERVER_PORT'] ?? '').trim();
  int? envPort;
  if (envPortRaw.isNotEmpty) {
    envPort = int.tryParse(envPortRaw);
    if (envPort == null || envPort < 0 || envPort > 65535) {
      throw const ServerCliUsageException(
          'منفذ غير صالح في MILANO_SERVER_PORT');
    }
  }

  final envBindRaw = (env['MILANO_SERVER_BIND'] ?? '').trim();
  final effectiveBind =
      bindAddress ?? (envBindRaw.isEmpty ? null : parseBind(envBindRaw));
  final envAllowLan = (env['MILANO_ALLOW_LAN'] ?? '').trim().toLowerCase();
  final effectiveAllowLan =
      allowLan || envAllowLan == '1' || envAllowLan == 'true';
  final effectiveCert = tlsCertificate ?? (env['MILANO_TLS_CERT'] ?? '').trim();
  final effectiveKey = tlsPrivateKey ?? (env['MILANO_TLS_KEY'] ?? '').trim();
  if (effectiveCert.isEmpty != effectiveKey.isEmpty) {
    throw const ServerCliUsageException(
        'TLS يحتاج شهادة السيرفر ومفتاحها معاً (--tls-cert و--tls-key)');
  }

  final effectiveRole =
      (role ?? (env['MILANO_SERVER_ROLE'] ?? '').trim()).toLowerCase();
  if (effectiveRole.isNotEmpty &&
      effectiveRole != 'primary' &&
      effectiveRole != 'backup') {
    throw const ServerCliUsageException(
        'الدور يجب أن يكون primary أو backup');
  }

  if (discardPlaintext && !encryptDatabase) {
    throw const ServerCliUsageException(
        '--discard-plaintext يستعمل مع --encrypt-database فقط');
  }

  if (promote && (!isolationConfirmed || (reason ?? '').trim().isEmpty)) {
    throw const ServerCliUsageException(
        'الترقية الطارئة تتطلب --confirm-primary-isolated و--reason');
  }
  if (!promote && (isolationConfirmed || reason != null)) {
    throw const ServerCliUsageException(
        '--confirm-primary-isolated و--reason مع --promote-after-isolation فقط');
  }

  if (restoreBackup != null && !restoreConfirmed) {
    throw const ServerCliUsageException(
        'الاستعادة تستبدل القاعدة وتتطلب --confirm-restore');
  }
  if (restoreBackup == null &&
      (restoreConfirmed ||
          restoreAgent != null ||
          allowOlder ||
          allowLegacy)) {
    throw const ServerCliUsageException(
        'خيارات الاستعادة تستعمل مع --restore-backup فقط');
  }

  if (setPassphrase && clearPassphrase) {
    throw const ServerCliUsageException(
        'اختر --set-backup-passphrase أو --clear-backup-passphrase');
  }

  if (importLegacy == null && (importConfirmed || milanoJson != null)) {
    throw const ServerCliUsageException(
        'خيارات النقل تستعمل مع --import-legacy فقط');
  }
  // لا نقل إلى قاعدة افتراضية بالسهو: الهدف يسمّى صراحةً.
  if (importLegacy != null &&
      database == null &&
      (env['MILANO_SERVER_DB'] ?? '').trim().isEmpty) {
    throw const ServerCliUsageException('النقل يتطلب --database صراحةً');
  }

  return ServerCliRun(ServerCliConfig(
    databasePath: path,
    port: port ?? envPort ?? ServerCliConfig.defaultPort,
    bindAddress: effectiveBind,
    allowLan: effectiveAllowLan,
    tlsCertificatePath: effectiveCert.isEmpty ? null : effectiveCert,
    tlsPrivateKeyPath: effectiveKey.isEmpty ? null : effectiveKey,
    serverRole: effectiveRole.isEmpty ? 'primary' : effectiveRole,
    encryptDatabase: encryptDatabase,
    discardPlaintext: discardPlaintext,
    stopFilePath: stopFile,
    promoteAfterIsolation: promote,
    reason: reason?.trim(),
    restoreBackupPath: restoreBackup,
    restoreAgent: restoreAgent?.trim(),
    allowOlderBackup: allowOlder,
    allowLegacyPayload: allowLegacy,
    setBackupPassphrase: setPassphrase,
    clearBackupPassphrase: clearPassphrase,
    applyBackupRetention: applyRetention,
    importLegacyPath: importLegacy,
    milanoJsonPath: milanoJson,
    confirmImport: importConfirmed,
  ));
}

/// مقبض السيرفر المشغّل: يكفي العنوان والمنفذ والإيقاف النظيف.
abstract interface class ServerCliHandle {
  int get port;
  String get host;
  Future<void> stop();
}

/// يكتمل عند ظهور ملف طلب الإيقاف.
Future<void> waitForStopFile(String path,
    {Duration poll = const Duration(milliseconds: 500)}) async {
  while (!await File(path).exists()) {
    await Future<void>.delayed(poll);
  }
}

typedef ServerCliStarter = Future<ServerCliHandle> Function(
    ServerCliConfig config);

/// يشغّل السيرفر بلا واجهة وينتظر إشارة الإيقاف ثم يوقف بالترتيب المعاكس.
///
/// - يُرجع 0 عند إيقاف نظيف، 64 لخطأ استخدام، و1 لفشل بدء/إيقاف.
/// - السجل لا يحوي مسار القاعدة ولا أي سرّ؛ نوع الاستثناء فقط عند الفشل.
Future<int> runServerCli({
  required List<String> args,
  required ServerCliStarter start,
  required Future<void> shutdown,
  required String defaultDatabasePath,
  void Function(String line)? log,
  Map<String, String>? environment,
}) async {
  final out = log ?? stdout.writeln;

  final ServerCliCommand command;
  try {
    command = parseServerCli(
      args,
      defaultDatabasePath: defaultDatabasePath,
      environment: environment,
    );
  } on ServerCliUsageException catch (error) {
    out(error.message);
    out(serverCliUsage);
    return 64;
  }

  if (command is ServerCliHelp) {
    out(serverCliUsage);
    return 0;
  }

  final config = (command as ServerCliRun).config;
  final ServerCliHandle handle;
  try {
    handle = await start(config);
  } catch (error) {
    out('تعذّر بدء السيرفر: ${error.runtimeType}');
    return 1;
  }

  out('السيرفر المركزي يعمل على ${handle.host}:${handle.port} (api v1)');
  try {
    await shutdown;
  } catch (_) {
    // إشارة غير متاحة على المنصة ليست فشلاً.
  }

  try {
    await handle.stop();
  } catch (error) {
    out('تعذّر إيقاف السيرفر نظيفاً: ${error.runtimeType}');
    return 1;
  }
  out('توقف السيرفر المركزي');
  return 0;
}

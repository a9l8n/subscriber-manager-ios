import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:cryptography/cryptography.dart';

import '../../services/cloud_backup_envelope.dart';

class BackupFormatException implements Exception {
  final String message;
  const BackupFormatException(this.message);
  @override
  String toString() => 'BackupFormatException($message)';
}

class BackupAuthenticationFailed extends BackupFormatException {
  const BackupAuthenticationFailed()
      : super('عبارة التشفير غير صحيحة أو النسخة تالفة/معدّلة');
}

/// Manifest مؤكد التشكيل يُشفَّر ويُصادَق عليه مع القاعدة.
class BackupManifest {
  const BackupManifest({
    required this.backupId,
    required this.createdAt,
    required this.appVersion,
    required this.schemaVersion,
    required this.agentId,
    required this.deviceId,
    required this.operationWatermark,
    required this.committedOperations,
    required this.ledgerEntries,
    required this.tableCounts,
    required this.databaseSha256,
    required this.financialFingerprint,
    required this.integrity,
    this.operationEventWatermark = 0,
    this.operationEventChain = '',
    this.manifestVersion = 1,
    this.databaseEncryption = databaseEncryptionNone,
    this.databaseSalt = '',
    this.schemaFingerprint = '',
  });

  static const String format = 'milano.db-backup.manifest';
  static const int currentVersion = 1;

  /// حمولة النسخة: قاعدة نصية قديمة، أو SQLCipher بمفتاح مشتق من العبارة.
  static const String databaseEncryptionNone = 'none';
  static const String databaseEncryptionSqlCipher = 'sqlcipher-hkdf-v1';

  final int manifestVersion;
  final String backupId;
  final String createdAt;
  final String appVersion;
  final int schemaVersion;
  final String agentId;
  final String deviceId;
  final int operationWatermark;
  final int committedOperations;
  final int ledgerEntries;
  final Map<String, int> tableCounts;
  final String databaseSha256;
  final String financialFingerprint;
  final String integrity;

  /// نوع تشفير حمولة القاعدة (الطبقة الداخلية فوق مغلف العبارة).
  final String databaseEncryption;

  /// ملح اشتقاق مفتاح staging المشفّر (base64)؛ ليس سراً.
  final String databaseSalt;

  /// بصمة المخطط (فارغة في النسخ القديمة قبل إضافة الحقل).
  final String schemaFingerprint;

  bool get hasEncryptedDatabase =>
      databaseEncryption == databaseEncryptionSqlCipher;

  /// سجل العمليات الدائم: أكبر id وبصمة السلسلة (كشف الانحراف).
  final int operationEventWatermark;
  final String operationEventChain;

  Map<String, dynamic> toJson() => {
        'format': format,
        'manifestVersion': manifestVersion,
        'backupId': backupId,
        'createdAt': createdAt,
        'appVersion': appVersion,
        'schemaVersion': schemaVersion,
        'agentId': agentId,
        'deviceId': deviceId,
        'operationWatermark': operationWatermark,
        'committedOperations': committedOperations,
        'ledgerEntries': ledgerEntries,
        'tableCounts': tableCounts,
        'databaseSha256': databaseSha256,
        'financialFingerprint': financialFingerprint,
        'integrity': integrity,
        'operationEventWatermark': operationEventWatermark,
        if (operationEventChain.isNotEmpty)
          'operationEventChain': operationEventChain,
        if (databaseEncryption != databaseEncryptionNone)
          'databaseEncryption': databaseEncryption,
        if (databaseSalt.isNotEmpty) 'databaseSalt': databaseSalt,
        if (schemaFingerprint.isNotEmpty)
          'schemaFingerprint': schemaFingerprint,
      };

  factory BackupManifest.fromJson(Object? json) {
    if (json is! Map) throw const BackupFormatException('manifest غير صالح');
    final m = Map<String, dynamic>.from(json);
    if (m['format'] != format) {
      throw const BackupFormatException('manifest ليس من هذا التطبيق');
    }
    final version = (m['manifestVersion'] as num?)?.toInt() ?? 0;
    if (version < 1 || version > currentVersion) {
      throw BackupFormatException('إصدار manifest غير مدعوم: $version');
    }
    String text(String key) {
      final value = '${m[key] ?? ''}'.trim();
      if (value.isEmpty) {
        throw BackupFormatException('manifest: $key مفقود');
      }
      return value;
    }

    int number(String key) {
      final value = (m[key] as num?)?.toInt();
      if (value == null || value < 0) {
        throw BackupFormatException('manifest: $key غير صالح');
      }
      return value;
    }

    String hex(String key) {
      final value = text(key);
      if (!RegExp(r'^[0-9a-f]{64}$').hasMatch(value)) {
        throw BackupFormatException('manifest: $key ليس SHA-256');
      }
      return value;
    }

    final schemaVersion = number('schemaVersion');
    if (schemaVersion < 1) {
      throw const BackupFormatException('manifest: schemaVersion');
    }
    final counts = m['tableCounts'];
    if (counts is! Map) {
      throw const BackupFormatException('manifest: tableCounts');
    }
    final historyWatermark =
        (m['operationEventWatermark'] as num?)?.toInt() ?? 0;
    final historyChain = '${m['operationEventChain'] ?? ''}';
    if (historyChain.isNotEmpty &&
        !RegExp(r'^[0-9a-f]{16}$').hasMatch(historyChain)) {
      throw const BackupFormatException('manifest: operationEventChain');
    }
    final databaseEncryption =
        '${m['databaseEncryption'] ?? databaseEncryptionNone}'.trim();
    if (databaseEncryption != databaseEncryptionNone &&
        databaseEncryption != databaseEncryptionSqlCipher) {
      throw const BackupFormatException(
          'manifest: databaseEncryption غير مدعوم');
    }
    final databaseSalt = '${m['databaseSalt'] ?? ''}'.trim();
    if (databaseEncryption == databaseEncryptionSqlCipher) {
      int saltLength;
      try {
        saltLength = base64Decode(databaseSalt).length;
      } catch (_) {
        throw const BackupFormatException('manifest: databaseSalt ليس base64');
      }
      if (saltLength != 24) {
        throw const BackupFormatException('manifest: databaseSalt غير صالح');
      }
    } else if (databaseSalt.isNotEmpty) {
      throw const BackupFormatException(
          'manifest: databaseSalt بلا databaseEncryption');
    }
    final schemaFingerprint = '${m['schemaFingerprint'] ?? ''}'.trim();
    if (schemaFingerprint.isNotEmpty &&
        !RegExp(r'^[0-9a-f]{64}$').hasMatch(schemaFingerprint)) {
      throw const BackupFormatException('manifest: schemaFingerprint');
    }
    return BackupManifest(
      manifestVersion: version,
      backupId: text('backupId'),
      createdAt: text('createdAt'),
      appVersion: text('appVersion'),
      schemaVersion: schemaVersion,
      agentId: text('agentId'),
      deviceId: text('deviceId'),
      operationWatermark: number('operationWatermark'),
      committedOperations: number('committedOperations'),
      ledgerEntries: number('ledgerEntries'),
      tableCounts: {
        for (final entry in counts.entries)
          '${entry.key}': (entry.value as num).toInt()
      },
      databaseSha256: hex('databaseSha256'),
      financialFingerprint: hex('financialFingerprint'),
      integrity: text('integrity'),
      operationEventWatermark: historyWatermark,
      operationEventChain: historyChain,
      databaseEncryption: databaseEncryption,
      databaseSalt: databaseSalt,
      schemaFingerprint: schemaFingerprint,
    );
  }
}

class BackupArtifact {
  const BackupArtifact({
    required this.backupId,
    required this.envelopeJson,
    required this.envelopeSha256,
    required this.manifest,
  });
  final String backupId;
  final String envelopeJson;
  final String envelopeSha256;
  final BackupManifest manifest;
}

enum BackupPayloadKind { databaseV2, legacyEncryptedV1, legacyJson }

/// مغلف النسخ v2: AES-256-GCM + PBKDF2-SHA256 بعبارة المستخدم.
///
/// - الملح 24 بايت عشوائي وnonce عشوائي من المكتبة.
/// - AAD يربط الترويسة (الصيغة/الإصدار/التاريخ/الملح/عدد الدورات) بالمحتوى.
/// - لا يتضمن أي مفتاح جهاز: الاستعادة ممكنة على جهاز آخر بالعبارة فقط.
class BackupEnvelopeV2 {
  const BackupEnvelopeV2._();

  static const String format = 'milano.db-backup.v2';
  static const String envelopeVersion = '1';
  static const String kdfName = 'pbkdf2-sha256';
  static const int kdfIterations = 310000;
  static const int kdfBits = 256;
  static const int _maxBytes = 512 * 1024 * 1024;

  static final AesGcm _cipher = AesGcm.with256bits();
  static final Pbkdf2 _kdf = Pbkdf2(
      macAlgorithm: Hmac.sha256(), iterations: kdfIterations, bits: kdfBits);

  static const String _databaseKeyInfo = 'milano.db-backup.sqlcipher-staging';

  /// ملح عشوائي لاشتقاق مفتاح الطبقة الداخلية (24 بايت).
  static List<int> newDatabaseSalt() =>
      [..._cipher.newNonce(), ..._cipher.newNonce()];

  /// مفتاح SQLCipher للحمولة الداخلية، مشتق من عبارة المستخدم والملح المخزّن
  /// في manifest. HKDF كافٍ لأن الطبقة الداخلية محمية أيضاً بمغلف AES-GCM
  /// الخارجي (لا تُرى قبل فك العبارة).
  static Future<List<int>> deriveDatabaseKey({
    required String passphrase,
    required List<int> salt,
  }) async {
    final key = await Hkdf(hmac: Hmac.sha256(), outputLength: 32).deriveKey(
      secretKey: SecretKey(utf8.encode(passphrase)),
      nonce: salt,
      info: utf8.encode(_databaseKeyInfo),
    );
    return key.extractBytes();
  }

  static BackupPayloadKind classify(String json) {
    try {
      final value = jsonDecode(json);
      if (value is Map && value['format'] == format) {
        return BackupPayloadKind.databaseV2;
      }
      if (value is Map && value['format'] == CloudBackupEnvelope.format) {
        return BackupPayloadKind.legacyEncryptedV1;
      }
    } catch (_) {}
    return BackupPayloadKind.legacyJson;
  }

  static Future<String> seal({
    required Uint8List databaseBytes,
    required BackupManifest manifest,
    required String passphrase,
    DateTime? now,
  }) async {
    if (passphrase.length < 12) {
      throw const BackupFormatException(
          'عبارة التشفير تحتاج 12 حرفاً على الأقل');
    }
    if (databaseBytes.length > _maxBytes) {
      throw const BackupFormatException('حجم القاعدة أكبر من الحد المدعوم');
    }
    final createdAt = (now ?? DateTime.now()).toUtc().toIso8601String();
    final salt = [..._cipher.newNonce(), ..._cipher.newNonce()];
    final metadata = {
      'format': format,
      'version': envelopeVersion,
      'createdAt': createdAt,
      'kdf': kdfName,
      'iterations': kdfIterations,
      'compression': 'gzip',
      'salt': base64Encode(salt),
    };
    final key = await _kdf.deriveKey(
      secretKey: SecretKey(utf8.encode(passphrase)),
      nonce: salt,
    );
    // الضغط قبل التشفير يقلّل حجم النسخة ووقت AES-GCM (القاعدة نفسها مضغوطة أصلاً).
    final compressed = gzip.encode(databaseBytes);
    final plain = utf8.encode(jsonEncode({
      'manifest': manifest.toJson(),
      'database': base64Encode(compressed),
    }));
    final box = await _cipher.encrypt(
      plain,
      secretKey: key,
      aad: utf8.encode(jsonEncode(metadata)),
    );
    return jsonEncode({
      ...metadata,
      'nonce': base64Encode(box.nonce),
      'mac': base64Encode(box.mac.bytes),
      'data': base64Encode(box.cipherText),
    });
  }

  static Future<({BackupManifest manifest, Uint8List databaseBytes})> open(
      String json, String passphrase) async {
    Map<String, dynamic> value;
    try {
      final decoded = jsonDecode(json);
      if (decoded is! Map || decoded['format'] != format) {
        throw const BackupFormatException('ليست نسخة قاعدة v2');
      }
      value = Map<String, dynamic>.from(decoded);
    } catch (error) {
      if (error is BackupFormatException) rethrow;
      throw const BackupFormatException('ملف النسخة غير صالح أو مبتور');
    }
    if ('${value['version']}' != envelopeVersion ||
        '${value['kdf']}' != kdfName ||
        (value['iterations'] as num?)?.toInt() != kdfIterations) {
      throw const BackupFormatException('إصدار/خوارزمية النسخة غير مدعومة');
    }
    final salt = base64Decode('${value['salt']}');
    if (salt.length != 24) {
      throw const BackupFormatException('ملح غير صالح');
    }
    // نفس ترتيب مفاتيح AAD المستعمل في seal حرفياً (JSON حساس للترتيب).
    final metadata = {
      for (final key in const [
        'format',
        'version',
        'createdAt',
        'kdf',
        'iterations',
        'compression',
        'salt',
      ])
        if (value[key] != null) key: value[key],
    };
    try {
      final key = await _kdf.deriveKey(
        secretKey: SecretKey(utf8.encode(passphrase)),
        nonce: salt,
      );
      final bytes = await _cipher.decrypt(
        SecretBox(
          base64Decode('${value['data']}'),
          nonce: base64Decode('${value['nonce']}'),
          mac: Mac(base64Decode('${value['mac']}')),
        ),
        secretKey: key,
        aad: utf8.encode(jsonEncode(metadata)),
      );
      final decoded = jsonDecode(utf8.decode(bytes));
      if (decoded is! Map) {
        throw const BackupFormatException('محتوى النسخة غير صالح');
      }
      final manifest = BackupManifest.fromJson(decoded['manifest']);
      final stored = base64Decode('${decoded['database']}');
      if (stored.length > _maxBytes) {
        throw const BackupFormatException('حجم القاعدة أكبر من الحد');
      }
      final database =
          metadata['compression'] == 'gzip' ? gzip.decode(stored) : stored;
      if (database.length > _maxBytes) {
        throw const BackupFormatException('حجم القاعدة أكبر من الحد');
      }
      return (manifest: manifest, databaseBytes: Uint8List.fromList(database));
    } on BackupFormatException {
      rethrow;
    } catch (_) {
      throw const BackupAuthenticationFailed();
    }
  }

  /// استعادة صيغ iCloud/Drive القديمة: مغلف v1 (JSON مشفّر) أو JSON عادي.
  static Future<Map<String, dynamic>> openLegacyJson(
      String json, String? passphrase) async {
    if (classify(json) == BackupPayloadKind.databaseV2) {
      throw const BackupFormatException(
          'نسخة قاعدة v2 — استخدم مسار الاستعادة');
    }
    final plain = await CloudBackupEnvelope.open(json, passphrase);
    final decoded = jsonDecode(plain);
    if (decoded is! Map) {
      throw const BackupFormatException('النسخة القديمة ليست كائناً');
    }
    return Map<String, dynamic>.from(decoded);
  }
}

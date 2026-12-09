import 'dart:math';

import 'package:sqflite/sqflite.dart';

import '../data/db/unit_of_work.dart';
import 'agent_identity.dart';
import 'api_tokens.dart';
import 'audit_log.dart';
import 'clock.dart';
import 'permissions.dart';

/// خطأ مصادقة/تفويض قابل للعرض للعميل بلا تفاصيل داخلية.
class ApiAuthException implements Exception {
  const ApiAuthException(this.code, this.message, {this.status = 401});

  final String code;
  final String message;
  final int status;

  @override
  String toString() => 'ApiAuthException($code)';
}

/// هوية الجلسة بعد التحقق منها على السيرفر.
class ApiSessionAuth {
  const ApiSessionAuth({
    required this.sessionId,
    required this.deviceId,
    required this.deviceName,
    required this.role,
    required this.expiresAt,
    this.agent,
  });

  final String sessionId;
  final String deviceId;
  final String deviceName;
  final ApiRole role;
  final DateTime expiresAt;
  final AgentIdentity? agent;

  Set<String> get permissions => role.permissions;

  bool can(String permission) => permissions.contains(permission);
}

/// جلسة صادرة حديثاً: الرمز يُعرض للعميل **مرة واحدة فقط** ولا يُخزَّن نصاً.
class IssuedSession {
  const IssuedSession(
      {required this.token, required this.auth, this.deviceSecret});

  final String token;

  /// سر الجهاز الدائم (أدوار الشريك فقط): يُعرض مرة واحدة عند الاقتران.
  final String? deviceSecret;
  final ApiSessionAuth auth;
}

class IssuedPairingCode {
  const IssuedPairingCode({
    required this.code,
    required this.role,
    required this.expiresAt,
  });

  final String code;
  final ApiRole role;
  final DateTime expiresAt;
}

class DeviceSummary {
  const DeviceSummary(this._row);

  final Map<String, Object?> _row;

  String get deviceId => '${_row['device_id']}';
  String get name => '${_row['name']}';
  String get platform => '${_row['platform']}';
  ApiRole get role => ApiRole.tryParse('${_row['role']}') ?? ApiRole.viewer;
  String get status => '${_row['status']}';
  String get createdAt => '${_row['created_at']}';
  String? get lastSeenAt => _row['last_seen_at'] as String?;
  String? get revokedAt => _row['revoked_at'] as String?;

  Map<String, Object?> toJson() => {
        'deviceId': deviceId,
        'name': name,
        'platform': platform,
        'role': role.wireName,
        'status': status,
        'createdAt': createdAt,
        if (lastSeenAt != null) 'lastSeenAt': lastSeenAt,
        if (revokedAt != null) 'revokedAt': revokedAt,
      };
}

/// إدارة الجلسات والأجهزة والصلاحيات للـAPI المركزي.
///
/// قواعد ثابتة:
/// - كلمة مرور البوابة لا تُخزَّن ولا تُسجَّل؛ تُمرَّر للمصادقة ثم تُنسى.
/// - الرموز تُخزَّن مجزّأة فقط، وأي تعديل مباشر على قاعدة الجلسات يلغيها.
/// - `owner` تُمنح فقط بالدخول عبر بوابة المشروع الوطني، لا بالاقتران.
/// - إلغاء الجهاز يلغي كل جلساته فوراً.
class AuthService {
  AuthService(
    this._db, {
    required PortalAuthenticator portal,
    Clock? clock,
    Random? random,
    this.sessionTtl = const Duration(hours: 12),
    this.pairingTtl = const Duration(minutes: 10),
    this.credentialIdleLimit = const Duration(days: 30),
  })  : _portal = portal,
        _clock = clock ?? systemClock,
        _random = random ?? Random.secure();

  final Database _db;
  final PortalAuthenticator _portal;
  final Clock _clock;
  final Random _random;
  final Duration sessionTtl;
  final Duration pairingTtl;

  /// سر لم يُستعمل طوال هذه المدة يسقط ويلزم اقتران جديد.
  final Duration credentialIdleLimit;

  // ---------- الدخول ----------

  /// دخول الوكيل ببيانات حسابه في بوابة المشروع الوطني نفسها.
  /// لا يُنشئ حساب MILANO منفصلاً، ولا يحفظ كلمة المرور.
  Future<IssuedSession> loginWithPortal({
    required String username,
    required String password,
    required String deviceName,
    required String platform,
    String? deviceId,
  }) async {
    final user = username.trim();
    if (user.isEmpty || password.isEmpty) {
      throw const ApiAuthException(
          'invalid_credentials', 'أدخل اسم المستخدم وكلمة المرور');
    }

    final AgentIdentity identity;
    PortalHandoff? handoff;
    try {
      final portal = _portal;
      if (portal is HandoffPortalAuthenticator) {
        final held = await portal.authenticateHeld(
            username: user, password: password);
        identity = held.identity;
        handoff = held.handoff;
      } else {
        identity =
            await portal.authenticate(username: user, password: password);
      }
    } on PortalAuthException catch (error) {
      await _audit(
        action: 'auth.login',
        outcome: 'denied',
        detail: {'reason': 'portal-rejected'},
      );
      throw ApiAuthException('invalid_credentials', error.message);
    } catch (_) {
      await _audit(
        action: 'auth.login',
        outcome: 'failed',
        detail: {'reason': 'portal-unavailable'},
      );
      throw const ApiAuthException(
        'portal_unavailable',
        'تعذّر الاتصال ببوابة المشروع الوطني. تحقق من الاتصال وحاول مجدداً.',
        status: 503,
      );
    }
    try {
      return await _acceptIdentity(identity, handoff,
          deviceName: deviceName, platform: platform, deviceId: deviceId);
    } finally {
      handoff?.discard();
    }
  }

  Future<IssuedSession> _acceptIdentity(
    AgentIdentity identity,
    PortalHandoff? handoff, {
    required String deviceName,
    required String platform,
    String? deviceId,
  }) async {
    if (!identity.isUsable) {
      await _audit(
        action: 'auth.login',
        outcome: 'failed',
        detail: {'reason': 'identity-incomplete'},
      );
      throw const ApiAuthException(
          'identity_incomplete', 'لم تُرجع البوابة اسم الوكيل. حاول مجدداً.');
    }

    // السيرفر وقاعدته لوكيل واحد: أول حساب بوابة يدخل يُثبَّت، وأي حساب آخر
    // صحيح في البوابة لا يصبح مالكاً هنا.
    final bound = await savedIdentity();
    if (bound != null && bound.portalAccountId != identity.portalAccountId) {
      await _audit(
        action: 'auth.login',
        outcome: 'denied',
        detail: {'reason': 'agent-mismatch'},
      );
      throw const ApiAuthException('agent_mismatch',
          'هذا السيرفر مرتبط بحساب وكيل آخر', status: 403);
    }

    final IssuedSession issued;
    try {
      issued = await _issueSession(
        identity: identity,
        role: ApiRole.owner,
        deviceName: deviceName,
        platform: platform,
        reuseDeviceId: deviceId,
        action: 'auth.login',
      );
    } on ApiAuthException catch (error) {
      // خسر السباق على قاعدة جديدة: المعاملة تراجعت، والرفض يُسجَّل خارجها.
      if (error.code == 'agent_mismatch') {
        await _audit(
          action: 'auth.login',
          outcome: 'denied',
          detail: {'reason': 'agent-mismatch'},
        );
      }
      rethrow;
    }

    // بعد القبول فقط تنتقل الجلسة المتحقَّقة إلى عميل المزامنة الدائم.
    if (handoff != null) {
      try {
        await handoff.accept();
      } catch (_) {
        await _audit(
          action: 'auth.portal_session',
          outcome: 'failed',
          actor: issued.auth.deviceId,
          sessionId: issued.auth.sessionId,
        );
      }
    }
    return issued;
  }

  /// اقتران جهاز برمز يُنشئه المالك. الدور لا يمكن أن يكون owner.
  Future<IssuedSession> pairDevice({
    required String code,
    required String deviceName,
    required String platform,
  }) async {
    final normalized = code.trim().toUpperCase();
    if (normalized.isEmpty) {
      throw const ApiAuthException(
          'invalid_pairing_code', 'رمز الاقتران غير صالح أو انتهت صلاحيته');
    }
    final codeHash = await ApiTokens.hash(normalized);
    final identity = await savedIdentity();

    return UnitOfWork(_db).run((txn) async {
      final rows = await txn.query('api_pairing_codes',
          where: 'code_hash = ?', whereArgs: [codeHash], limit: 1);
      if (rows.isEmpty) {
        throw const ApiAuthException('invalid_pairing_code',
            'رمز الاقتران غير صالح أو انتهت صلاحيته');
      }
      final row = rows.first;
      final role = ApiRole.tryParse('${row['role']}');
      if (role == null || role == ApiRole.owner) {
        throw const ApiAuthException(
            'invalid_pairing_code', 'رمز الاقتران غير صالح');
      }
      final now = _clock();
      if (row['used_at'] != null ||
          '${row['expires_at']}'.compareTo(isoStamp(now)) <= 0) {
        throw const ApiAuthException('invalid_pairing_code',
            'رمز الاقتران غير صالح أو انتهت صلاحيته');
      }
      final used = await txn.update(
        'api_pairing_codes',
        {'used_at': isoStamp(now)},
        where: 'code_hash = ? AND used_at IS NULL',
        whereArgs: [codeHash],
      );
      if (used != 1) {
        throw const ApiAuthException(
            'invalid_pairing_code', 'رمز الاقتران غير صالح');
      }

      final issued = await _insertSession(
        txn: txn,
        role: role,
        deviceName: deviceName,
        platform: platform,
        now: now,
        identity: identity,
      );
      await AuditLog(txn.raw, clock: _clock).append(
        action: 'auth.pair',
        outcome: 'success',
        actor: issued.auth.deviceId,
        sessionId: issued.auth.sessionId,
        detail: {'role': role.wireName},
      );
      // كل جهاز مقترن (شريك/مدير/موظف/مشاهد) يحصل على سرّ جهاز خاص به: ينتهي رمز
      // الجلسة بعد ساعات فيُجدَّد بصمت بدل مطالبة الموظف باقتران جديد. السرّ مجزّأ
      // بالسيرفر، يُلغى بفصل الجهاز، ويسقط بعد خمول الحد الأقصى.
      final secret = ApiTokens.newToken(_random);
      await txn.insert('api_device_credentials', {
        'device_id': issued.auth.deviceId,
        'secret_hash': await ApiTokens.hash(secret),
        'created_at': isoStamp(now),
        'last_used_at': isoStamp(now),
      });
      return IssuedSession(
          token: issued.token, auth: issued.auth, deviceSecret: secret);
    });
  }

  /// جلسة جديدة لنفس الجهاز بسره الدائم. جلساته السابقة تُلغى.
  Future<IssuedSession> renewSession({
    required String deviceId,
    required String deviceSecret,
  }) async {
    final id = deviceId.trim();
    final secretHash = await ApiTokens.hash(deviceSecret.trim());
    final identity = await savedIdentity();
    final issued = await UnitOfWork(_db).run((txn) async {
      final now = _clock();
      final credential = await txn.query('api_device_credentials',
          where: 'device_id = ? AND secret_hash = ?',
          whereArgs: [id, secretHash],
          limit: 1);
      if (credential.isEmpty) return null;
      final device = await txn.query('api_devices',
          where: 'device_id = ? AND status = ?',
          whereArgs: [id, 'active'],
          limit: 1);
      final lastUsed =
          DateTime.tryParse('${credential.first['last_used_at']}');
      // الدور من سجل الجهاز الحالي (تغييره يسري)، ولا يُجدَّد جهاز مالك.
      final deviceRole = device.isEmpty
          ? null
          : ApiRole.tryParse('${device.first['role']}');
      if (device.isEmpty ||
          deviceRole == null ||
          deviceRole == ApiRole.owner ||
          lastUsed == null ||
          now.difference(lastUsed) > credentialIdleLimit) {
        return null;
      }
      await txn.update('api_sessions', {'revoked_at': isoStamp(now)},
          where: 'device_id = ? AND revoked_at IS NULL', whereArgs: [id]);
      final next = await _insertSession(
        txn: txn,
        role: deviceRole,
        deviceName: '${device.first['name']}',
        platform: '${device.first['platform']}',
        now: now,
        identity: identity,
        reuseDeviceId: id,
      );
      await txn.update(
          'api_device_credentials', {'last_used_at': isoStamp(now)},
          where: 'device_id = ?', whereArgs: [id]);
      await AuditLog(txn.raw, clock: _clock).append(
        action: 'auth.renew',
        outcome: 'success',
        actor: id,
        sessionId: next.auth.sessionId,
      );
      return next;
    });
    if (issued == null) {
      await _audit(action: 'auth.renew', outcome: 'denied');
      throw const ApiAuthException('invalid_device_credential',
          'تعذّر تجديد الجلسة. اقرن الجهاز من جديد.');
    }
    return issued;
  }

  Future<IssuedSession> _issueSession({
    required AgentIdentity identity,
    required ApiRole role,
    required String deviceName,
    required String platform,
    required String action,
    String? reuseDeviceId,
  }) async {
    return UnitOfWork(_db).run((txn) async {
      final now = _clock();
      // الفحص يتكرر داخل معاملة الكتابة: دخولان متزامنان لحسابين على قاعدة
      // جديدة لا يجعلان الثاني يحل محل الأول.
      final existing =
          await txn.raw.query('api_identity', where: 'id = 1', limit: 1);
      if (existing.isNotEmpty &&
          existing.first['portal_account_id'] != identity.portalAccountId) {
        throw const ApiAuthException('agent_mismatch',
            'هذا السيرفر مرتبط بحساب وكيل آخر', status: 403);
      }
      // هوية الوكيل الموثوقة (آخر اسم حقيقي من البوابة) تُحفظ للعرض عند الانقطاع.
      await txn.raw.insert(
        'api_identity',
        {
          'id': 1,
          'portal_account_id': identity.portalAccountId,
          'agent_name': identity.agentName,
          'updated_at': isoStamp(now),
        },
        conflictAlgorithm: ConflictAlgorithm.replace,
      );
      final issued = await _insertSession(
        txn: txn,
        role: role,
        deviceName: deviceName,
        platform: platform,
        now: now,
        identity: identity,
        reuseDeviceId: reuseDeviceId,
      );
      await AuditLog(txn.raw, clock: _clock).append(
        action: action,
        outcome: 'success',
        actor: issued.auth.deviceId,
        sessionId: issued.auth.sessionId,
        detail: {'role': role.wireName},
      );
      return issued;
    });
  }

  Future<IssuedSession> _insertSession({
    required UnitOfWorkTxn txn,
    required ApiRole role,
    required String deviceName,
    required String platform,
    required DateTime now,
    AgentIdentity? identity,
    String? reuseDeviceId,
  }) async {
    String deviceId;
    var reused = false;
    if (reuseDeviceId != null && reuseDeviceId.trim().isNotEmpty) {
      final existing = await txn.query('api_devices',
          where: 'device_id = ? AND status = ?',
          whereArgs: [reuseDeviceId.trim(), 'active'],
          limit: 1);
      // لا يتبنّى دخولٌ هويةَ جهاز بدور آخر: سجل التدقيق ينسب العمل للجهاز.
      reused = existing.isNotEmpty && existing.first['role'] == role.wireName;
      deviceId = reused ? reuseDeviceId.trim() : ApiTokens.newId('dev', _random);
    } else {
      deviceId = ApiTokens.newId('dev', _random);
    }

    final name = deviceName.trim().isEmpty ? 'جهاز' : deviceName.trim();
    final plat = platform.trim().isEmpty ? 'unknown' : platform.trim();
    if (reused) {
      await txn.update('api_devices', {'last_seen_at': isoStamp(now)},
          where: 'device_id = ?', whereArgs: [deviceId]);
    } else {
      await txn.insert('api_devices', {
        'device_id': deviceId,
        'name': name,
        'platform': plat,
        'role': role.wireName,
        'status': 'active',
        'created_at': isoStamp(now),
        'last_seen_at': isoStamp(now),
      });
    }

    final token = ApiTokens.newToken(_random);
    final tokenHash = await ApiTokens.hash(token);
    final sessionId = ApiTokens.newId('ses', _random);
    final expiresAt = now.add(sessionTtl);
    await txn.insert('api_sessions', {
      'session_id': sessionId,
      'device_id': deviceId,
      'token_hash': tokenHash,
      'role': role.wireName,
      'created_at': isoStamp(now),
      'expires_at': isoStamp(expiresAt),
      'last_used_at': isoStamp(now),
    });

    return IssuedSession(
      token: token,
      auth: ApiSessionAuth(
        sessionId: sessionId,
        deviceId: deviceId,
        deviceName: name,
        role: role,
        expiresAt: expiresAt,
        agent: identity,
      ),
    );
  }

  // ---------- التحقق ----------

  /// يتحقق من رمز Bearer ويعيد سياقاً آمناً. يرفض المنتهي والملغى والمجهول.
  Future<ApiSessionAuth> authenticate(String token) async {
    final trimmed = token.trim();
    if (trimmed.isEmpty || !ApiTokens.looksLikeToken(trimmed)) {
      throw const ApiAuthException('invalid_token', 'جلسة غير صالحة');
    }
    final tokenHash = await ApiTokens.hash(trimmed);
    final rows = await _db.rawQuery(
      '''
      SELECT s.session_id, s.device_id, s.role AS session_role, s.expires_at,
             s.revoked_at AS session_revoked_at, d.name AS device_name,
             d.role AS device_role, d.status AS device_status
      FROM api_sessions s JOIN api_devices d ON d.device_id = s.device_id
      WHERE s.token_hash = ?
      ''',
      [tokenHash],
    );
    if (rows.isEmpty) {
      throw const ApiAuthException('invalid_token', 'جلسة غير صالحة');
    }
    final row = rows.first;
    final now = _clock();
    if ('${row['device_status']}' != 'active') {
      throw const ApiAuthException(
          'device_revoked', 'الجهاز غير مصرح. تواصل مع مدير السيرفر.');
    }
    if (row['session_revoked_at'] != null) {
      throw const ApiAuthException(
          'session_revoked', 'أُلغيت الجلسة. سجّل الدخول من جديد.');
    }
    final expiresAt = DateTime.parse('${row['expires_at']}');
    if (!expiresAt.isAfter(now)) {
      throw const ApiAuthException(
          'session_expired', 'انتهت الجلسة. سجّل الدخول من جديد.');
    }
    final role = ApiRole.tryParse('${row['device_role']}') ??
        ApiRole.tryParse('${row['session_role']}') ??
        ApiRole.viewer;

    // تحديث آخر استخدام مرة في الدقيقة على الأكثر (لا كتابة لكل طلب).
    final last = await _db.query('api_sessions',
        columns: ['last_used_at'],
        where: 'session_id = ?',
        whereArgs: [row['session_id']],
        limit: 1);
    final lastUsed = DateTime.tryParse('${last.first['last_used_at'] ?? ''}');
    if (lastUsed == null || now.difference(lastUsed) > const Duration(minutes: 1)) {
      final stamp = isoStamp(now);
      await _db.update('api_sessions', {'last_used_at': stamp},
          where: 'session_id = ?', whereArgs: [row['session_id']]);
      await _db.update('api_devices', {'last_seen_at': stamp},
          where: 'device_id = ?', whereArgs: [row['device_id']]);
    }

    return ApiSessionAuth(
      sessionId: '${row['session_id']}',
      deviceId: '${row['device_id']}',
      deviceName: '${row['device_name']}',
      role: role,
      expiresAt: expiresAt,
      agent: await savedIdentity(),
    );
  }

  Future<void> logout(ApiSessionAuth auth) async {
    final changed = await _db.update(
      'api_sessions',
      {'revoked_at': isoStamp(_clock())},
      where: 'session_id = ? AND revoked_at IS NULL',
      whereArgs: [auth.sessionId],
    );
    // الخروج ينهي اعتماد الجهاز أيضاً: العودة باقتران جديد.
    await _db.delete('api_device_credentials',
        where: 'device_id = ?', whereArgs: [auth.deviceId]);
    // لا إشعارات لجهاز خرج؛ يعيد تسجيل رمزه عند الدخول.
    await _db.delete('push_tokens',
        where: 'device_id = ?', whereArgs: [auth.deviceId]);
    await _audit(
      action: 'auth.logout',
      outcome: changed == 1 ? 'success' : 'noop',
      actor: auth.deviceId,
      sessionId: auth.sessionId,
    );
  }

  // ---------- الهوية ----------

  /// آخر هوية وكيل موثوقة محفوظة (تعمل دون اتصال). لا تحوي أسراراً.
  Future<AgentIdentity?> savedIdentity() async {
    final rows = await _db.query('api_identity', where: 'id = 1', limit: 1);
    if (rows.isEmpty) return null;
    return AgentIdentity.fromJson({
      'portalAccountId': rows.first['portal_account_id'],
      'agentName': rows.first['agent_name'],
    });
  }

  // ---------- الأجهزة والاقتران ----------

  Future<IssuedPairingCode> createPairingCode({
    required ApiRole role,
    required ApiSessionAuth by,
  }) async {
    if (role == ApiRole.owner) {
      throw const ApiAuthException(
          'forbidden', 'لا يمكن منح دور المالك بالاقتران', status: 403);
    }
    final now = _clock();
    final code = ApiTokens.newPairingCode(_random);
    final expiresAt = now.add(pairingTtl);
    await _db.insert('api_pairing_codes', {
      'code_hash': await ApiTokens.hash(code),
      'role': role.wireName,
      'created_at': isoStamp(now),
      'expires_at': isoStamp(expiresAt),
    });
    await _audit(
      action: 'device.pairing_code',
      outcome: 'success',
      actor: by.deviceId,
      sessionId: by.sessionId,
      detail: {'role': role.wireName},
    );
    return IssuedPairingCode(code: code, role: role, expiresAt: expiresAt);
  }

  Future<List<DeviceSummary>> listDevices() async {
    final rows = await _db.query('api_devices', orderBy: 'created_at DESC');
    return rows.map(DeviceSummary.new).toList();
  }

  /// إلغاء صلاحية جهاز: يلغي جلساته كلها فوراً. idempotent.
  Future<bool> revokeDevice(String deviceId, {required ApiSessionAuth by}) async {
    final changed = await UnitOfWork(_db).run((txn) async {
      final now = isoStamp(_clock());
      final n = await txn.update(
        'api_devices',
        {'status': 'revoked', 'revoked_at': now},
        where: 'device_id = ? AND status = ?',
        whereArgs: [deviceId, 'active'],
      );
      await txn.update(
        'api_sessions',
        {'revoked_at': now},
        where: 'device_id = ? AND revoked_at IS NULL',
        whereArgs: [deviceId],
      );
      await txn.delete('push_tokens',
          where: 'device_id = ?', whereArgs: [deviceId]);
      await txn.delete('api_device_credentials',
          where: 'device_id = ?', whereArgs: [deviceId]);
      await AuditLog(txn.raw, clock: _clock).append(
        action: 'device.revoke',
        outcome: n == 1 ? 'success' : 'noop',
        actor: by.deviceId,
        sessionId: by.sessionId,
        resource: deviceId,
      );
      return n == 1;
    });
    return changed;
  }

  Future<int> activeSessionCount() async {
    final rows = await _db.rawQuery(
      'SELECT COUNT(*) AS n FROM api_sessions '
      'WHERE revoked_at IS NULL AND expires_at > ?',
      [isoStamp(_clock())],
    );
    return (rows.first['n'] as num?)?.toInt() ?? 0;
  }

  Future<void> _audit({
    required String action,
    required String outcome,
    String? actor,
    String? sessionId,
    Map<String, Object?>? detail,
  }) =>
      AuditLog(_db, clock: _clock).append(
        action: action,
        outcome: outcome,
        actor: actor,
        sessionId: sessionId,
        detail: detail,
      );
}

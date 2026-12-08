import '../migration.dart';

/// بنية الـAPI المركزي (MILANO Central Server).
///
/// - `api_identity`: صف واحد يحفظ هوية الوكيل الموثوقة آخر مرة (اسم حقيقي من
///   البوابة) لعرضها عند انقطاع الاتصال؛ لا يحوي أي كلمة مرور.
/// - `api_devices`: كل جهاز مصرح له، ودوره وحالته (active/revoked).
/// - `api_sessions`: جلسات داخلية قصيرة العمر؛ تُخزَّن **بصمة** الرمز فقط.
/// - `api_pairing_codes`: رموز اقتران أحادية الاستخدام لبصمة فقط، بصلاحية قصيرة.
/// - `api_idempotency`: منع تكرار الطلبات المتغيرة بالمفتاح الرسمي.
/// - `api_audit_log`: سجل تدقيق دائم (إلحاق فقط) بلا أسرار.
///
/// لا تمسّ أي جدول مالي أو تشغيلي قائم.
final Migration migration0009CentralApi = Migration(
  version: 9,
  name: 'central_api',
  statements: [
    '''
    CREATE TABLE api_identity (
      id INTEGER PRIMARY KEY CHECK (id = 1),
      portal_account_id TEXT,
      agent_name TEXT,
      updated_at TEXT NOT NULL
    )
    ''',
    '''
    CREATE TABLE api_devices (
      device_id TEXT PRIMARY KEY,
      name TEXT NOT NULL,
      platform TEXT NOT NULL,
      role TEXT NOT NULL,
      status TEXT NOT NULL DEFAULT 'active' CHECK (status IN ('active','revoked')),
      created_at TEXT NOT NULL,
      last_seen_at TEXT,
      revoked_at TEXT
    )
    ''',
    '''
    CREATE TABLE api_sessions (
      session_id TEXT PRIMARY KEY,
      device_id TEXT NOT NULL REFERENCES api_devices(device_id),
      token_hash TEXT NOT NULL UNIQUE,
      role TEXT NOT NULL,
      created_at TEXT NOT NULL,
      expires_at TEXT NOT NULL,
      last_used_at TEXT,
      revoked_at TEXT
    )
    ''',
    'CREATE INDEX ix_api_sessions_device ON api_sessions(device_id)',
    'CREATE INDEX ix_api_sessions_expiry ON api_sessions(expires_at)',
    '''
    CREATE TABLE api_pairing_codes (
      code_hash TEXT PRIMARY KEY,
      role TEXT NOT NULL,
      created_at TEXT NOT NULL,
      expires_at TEXT NOT NULL,
      used_at TEXT
    )
    ''',
    '''
    CREATE TABLE api_idempotency (
      device_id TEXT NOT NULL,
      idem_key TEXT NOT NULL,
      endpoint TEXT NOT NULL,
      request_hash TEXT NOT NULL,
      state TEXT NOT NULL CHECK (state IN ('in_progress','completed')),
      response_status INTEGER,
      response_json TEXT,
      created_at TEXT NOT NULL,
      completed_at TEXT,
      PRIMARY KEY (device_id, idem_key)
    )
    ''',
    '''
    CREATE TABLE api_audit_log (
      seq INTEGER PRIMARY KEY AUTOINCREMENT,
      at TEXT NOT NULL,
      actor TEXT,
      session_id TEXT,
      action TEXT NOT NULL,
      resource TEXT,
      outcome TEXT NOT NULL,
      detail_json TEXT,
      request_id TEXT
    )
    ''',
    'CREATE INDEX ix_api_audit_at ON api_audit_log(at DESC)',
  ],
);

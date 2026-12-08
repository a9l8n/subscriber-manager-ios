import '../migration.dart';

/// CS5/CS4 — إشعارات الدفع: رمز كل جهاز، وطابور بمنع تكرار (حدث + جهاز)،
/// وإيقاف الفئات. لا يُخزَّن أي نص مالي أو اسم أو سر.
final Migration migration0016PushNotifications = Migration(
  version: 16,
  name: 'push_notifications',
  statements: [
    '''
    CREATE TABLE push_tokens (
      device_id TEXT PRIMARY KEY REFERENCES api_devices(device_id),
      token TEXT NOT NULL UNIQUE,
      updated_at TEXT NOT NULL
    )
    ''',
    '''
    CREATE TABLE push_queue (
      id INTEGER PRIMARY KEY AUTOINCREMENT,
      event_key TEXT NOT NULL,
      device_id TEXT NOT NULL,
      category TEXT NOT NULL,
      ref TEXT,
      status TEXT NOT NULL DEFAULT 'queued'
        CHECK (status IN ('queued', 'sent', 'failed', 'dropped')),
      attempts INTEGER NOT NULL DEFAULT 0,
      created_at TEXT NOT NULL,
      updated_at TEXT NOT NULL,
      UNIQUE (event_key, device_id)
    )
    ''',
    'CREATE INDEX ix_push_queue_status ON push_queue(status, id)',
    '''
    CREATE TABLE push_disabled (
      category TEXT PRIMARY KEY
    )
    ''',
  ],
);

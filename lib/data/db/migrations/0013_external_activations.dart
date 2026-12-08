import '../migration.dart';

/// CS4 — التفعيل الخارجي على السيرفر:
/// لقطة تاريخ انتهاء كل اشتراك بوابة لاكتشاف التفعيل القادم من الشركة،
/// وسجل مراجعة دائم لكل تفعيل مكتشف بمنع التكرار (اشتراك + تاريخ جديد).
///
/// لا يمس أي جدول مالي؛ الأثر المالي يُكتب فقط عند تأكيد المراجعة عبر
/// مسار العمليات المالية القائم.
final Migration migration0013ExternalActivations = Migration(
  version: 13,
  name: 'external_activations',
  statements: [
    '''
    CREATE TABLE external_activation_snapshot (
      portal_subscription_id TEXT PRIMARY KEY,
      expires_at TEXT NOT NULL,
      updated_at TEXT NOT NULL
    )
    ''',
    '''
    CREATE TABLE external_activations (
      id TEXT PRIMARY KEY,
      portal_subscription_id TEXT NOT NULL,
      subscriber_id TEXT,
      old_expires TEXT,
      new_expires TEXT NOT NULL,
      detected_at TEXT NOT NULL,
      status TEXT NOT NULL DEFAULT 'pending'
        CHECK (status IN ('pending', 'recorded_debt', 'recorded_paid', 'company_enabled', 'dismissed')),
      amount REAL,
      op_id TEXT,
      resolved_at TEXT,
      note TEXT,
      revision INTEGER NOT NULL DEFAULT 0,
      UNIQUE (portal_subscription_id, new_expires)
    )
    ''',
    'CREATE INDEX ix_external_activations_status ON external_activations(status, detected_at)',
    'CREATE INDEX ix_external_activations_sub ON external_activations(portal_subscription_id)',
  ],
);

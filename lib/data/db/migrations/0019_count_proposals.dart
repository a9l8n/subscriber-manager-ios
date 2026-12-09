import '../migration.dart';

/// فصل تسجيل الجرد عن اعتماد تسوية الفروقات: من يملك `inventory.count` فقط يسجّل
/// مقترح جرد (بلقطة الرصيد المسجّل وقتها والسبب)، ومن يملك `inventory.adjust`
/// يعتمده أو يرفضه. الجدول إضافي بالكامل: لا يمسّ أي جدول أو بيانات قائمة.
final Migration migration0019CountProposals = Migration(
  version: 19,
  name: 'count_proposals',
  statements: [
    '''
    CREATE TABLE inv_count_proposals (
      id TEXT PRIMARY KEY,
      product_id TEXT NOT NULL REFERENCES inv_products(id),
      counted_quantity REAL NOT NULL CHECK (counted_quantity >= 0),
      recorded_quantity REAL NOT NULL,
      unit_cost REAL,
      reason TEXT NOT NULL,
      status TEXT NOT NULL DEFAULT 'pending'
        CHECK (status IN ('pending', 'approved', 'rejected')),
      proposed_by TEXT NOT NULL,
      proposed_at TEXT NOT NULL,
      decided_by TEXT,
      decided_at TEXT,
      decision_note TEXT
    )
    ''',
    'CREATE INDEX idx_inv_count_proposals_status ON inv_count_proposals(status, proposed_at)',
  ],
);

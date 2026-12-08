import '../migration.dart';

/// CS6 — تكاليف النقل والمصاريف المباشرة على فواتير الشراء، وفرق مرتجع الشراء.
///
/// - التكلفة تُضاف للبضاعة مرة واحدة عند إنشاء الفاتورة؛ تسديد الآجل لاحقاً
///   حركة صندوق فقط ولا يعيد تقييم المخزون.
/// - `total_micro` يبقى مستحق المورّد؛ مبالغ الناقل في `charges_micro`.
/// - إضافة أعمدة وجداول فقط؛ لا يمس أي بيانات قائمة.
final Migration migration0014LandedCosts = Migration(
  version: 14,
  name: 'landed_costs',
  statements: [
    'ALTER TABLE inv_invoices ADD COLUMN transport_mode TEXT',
    'ALTER TABLE inv_invoices ADD COLUMN allocation_method TEXT',
    'ALTER TABLE inv_invoices ADD COLUMN charges_micro INTEGER NOT NULL DEFAULT 0',
    'ALTER TABLE inv_invoice_items ADD COLUMN charge_micro INTEGER NOT NULL DEFAULT 0',
    'ALTER TABLE inv_invoice_returns ADD COLUMN variance_micro INTEGER NOT NULL DEFAULT 0',
    '''
    CREATE TABLE inv_invoice_charges (
      id TEXT PRIMARY KEY,
      invoice_id TEXT NOT NULL REFERENCES inv_invoices(id),
      kind TEXT NOT NULL
        CHECK (kind IN ('external_carrier', 'owner_car', 'direct_expense')),
      amount_micro INTEGER NOT NULL CHECK (amount_micro > 0),
      payment TEXT NOT NULL CHECK (payment IN ('cash', 'credit', 'owner')),
      account TEXT NOT NULL DEFAULT 'cash',
      payee TEXT,
      note TEXT,
      paid_micro INTEGER NOT NULL DEFAULT 0,
      due_micro INTEGER NOT NULL DEFAULT 0,
      op_id TEXT NOT NULL,
      created_at TEXT NOT NULL
    )
    ''',
    'CREATE INDEX ix_inv_charges_invoice ON inv_invoice_charges(invoice_id)',
    'CREATE INDEX ix_inv_charges_due ON inv_invoice_charges(due_micro)',
    '''
    CREATE TABLE inv_charge_payments (
      id INTEGER PRIMARY KEY AUTOINCREMENT,
      charge_id TEXT NOT NULL REFERENCES inv_invoice_charges(id),
      amount_micro INTEGER NOT NULL CHECK (amount_micro > 0),
      account TEXT NOT NULL DEFAULT 'cash',
      transaction_uid TEXT,
      op_id TEXT NOT NULL,
      at TEXT NOT NULL,
      UNIQUE (op_id, charge_id)
    )
    ''',
    'CREATE INDEX ix_inv_charge_payments_charge ON inv_charge_payments(charge_id)',
  ],
);

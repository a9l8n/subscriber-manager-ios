import '../migration.dart';

/// CS6 — فواتير الشراء والبيع فوق أساس المخزون (0011):
/// رأس الفاتورة وأصنافها ومدفوعاتها ومرتجعاتها المرتبطة بالأصل، ومطالبات
/// الضمان. لا يمس أي جدول مالي أو مشتركين قائم.
///
/// - كل المبالغ أعداد صحيحة بالميكرو-دينار.
/// - `inv_invoices.op_id` فريد: نفس عملية الـAPI لا تنشئ فاتورتين أبداً.
/// - `inv_invoice_items.unit_id` فريد داخل الفاتورة (SQLite يسمح بتكرار NULL)
///   فلا تُدرج الوحدة المسلسلة نفسها مرتين في فاتورة واحدة.
/// - المرتجع يحمل التكلفة الأصلية للصنف (`cost_total_micro`) لا متوسط اليوم.
final Migration migration0012InventoryInvoices = Migration(
  version: 12,
  name: 'inventory_invoices',
  statements: [
    'ALTER TABLE inv_products ADD COLUMN warranty_days INTEGER NOT NULL DEFAULT 0',
    '''
    CREATE TABLE inv_invoices (
      id TEXT PRIMARY KEY,
      kind TEXT NOT NULL CHECK (kind IN ('purchase', 'sale')),
      number INTEGER NOT NULL,
      supplier_id TEXT,
      customer_id TEXT,
      status TEXT NOT NULL DEFAULT 'posted'
        CHECK (status IN ('posted', 'cancelled')),
      payment_type TEXT NOT NULL
        CHECK (payment_type IN ('cash', 'credit', 'partial')),
      subtotal_micro INTEGER NOT NULL DEFAULT 0,
      discount_micro INTEGER NOT NULL DEFAULT 0,
      transport_micro INTEGER NOT NULL DEFAULT 0,
      total_micro INTEGER NOT NULL DEFAULT 0,
      cost_micro INTEGER NOT NULL DEFAULT 0,
      profit_micro INTEGER NOT NULL DEFAULT 0,
      returned_total_micro INTEGER NOT NULL DEFAULT 0,
      returned_cost_micro INTEGER NOT NULL DEFAULT 0,
      paid_micro INTEGER NOT NULL DEFAULT 0,
      due_micro INTEGER NOT NULL DEFAULT 0,
      op_id TEXT NOT NULL,
      note TEXT,
      created_at TEXT NOT NULL,
      updated_at TEXT NOT NULL,
      UNIQUE (kind, number)
    )
    ''',
    'CREATE UNIQUE INDEX ux_inv_invoices_op ON inv_invoices(op_id)',
    'CREATE INDEX ix_inv_invoices_kind_created ON inv_invoices(kind, created_at)',
    'CREATE INDEX ix_inv_invoices_due ON inv_invoices(kind, due_micro)',
    '''
    CREATE TABLE inv_invoice_items (
      id INTEGER PRIMARY KEY AUTOINCREMENT,
      invoice_id TEXT NOT NULL REFERENCES inv_invoices(id),
      line_no INTEGER NOT NULL,
      product_id TEXT NOT NULL,
      unit_id TEXT,
      quantity REAL NOT NULL,
      unit_price_micro INTEGER NOT NULL,
      unit_cost_micro INTEGER NOT NULL DEFAULT 0,
      line_discount_micro INTEGER NOT NULL DEFAULT 0,
      total_micro INTEGER NOT NULL,
      net_total_micro INTEGER NOT NULL DEFAULT 0,
      cost_total_micro INTEGER NOT NULL DEFAULT 0,
      returned_quantity REAL NOT NULL DEFAULT 0,
      UNIQUE (invoice_id, line_no),
      UNIQUE (invoice_id, unit_id)
    )
    ''',
    'CREATE INDEX ix_inv_invoice_items_invoice ON inv_invoice_items(invoice_id, line_no)',
    'CREATE INDEX ix_inv_invoice_items_product ON inv_invoice_items(product_id)',
    '''
    CREATE TABLE inv_invoice_payments (
      id INTEGER PRIMARY KEY AUTOINCREMENT,
      invoice_id TEXT NOT NULL REFERENCES inv_invoices(id),
      amount_micro INTEGER NOT NULL,
      account TEXT NOT NULL DEFAULT 'cash',
      transaction_uid TEXT,
      op_id TEXT NOT NULL,
      at TEXT NOT NULL,
      note TEXT,
      UNIQUE (op_id)
    )
    ''',
    'CREATE INDEX ix_inv_invoice_payments_invoice ON inv_invoice_payments(invoice_id, id)',
    '''
    CREATE TABLE inv_invoice_returns (
      id TEXT PRIMARY KEY,
      invoice_id TEXT NOT NULL REFERENCES inv_invoices(id),
      kind TEXT NOT NULL CHECK (kind IN ('purchase_return', 'sale_return')),
      total_micro INTEGER NOT NULL,
      cost_micro INTEGER NOT NULL,
      refund_micro INTEGER NOT NULL DEFAULT 0,
      op_id TEXT NOT NULL,
      note TEXT,
      at TEXT NOT NULL
    )
    ''',
    'CREATE UNIQUE INDEX ux_inv_invoice_returns_op ON inv_invoice_returns(op_id)',
    'CREATE INDEX ix_inv_invoice_returns_invoice ON inv_invoice_returns(invoice_id, id)',
    '''
    CREATE TABLE inv_return_items (
      id INTEGER PRIMARY KEY AUTOINCREMENT,
      return_id TEXT NOT NULL REFERENCES inv_invoice_returns(id),
      invoice_item_id INTEGER NOT NULL REFERENCES inv_invoice_items(id),
      unit_id TEXT,
      quantity REAL NOT NULL,
      unit_price_micro INTEGER NOT NULL,
      unit_cost_micro INTEGER NOT NULL,
      total_micro INTEGER NOT NULL,
      cost_total_micro INTEGER NOT NULL
    )
    ''',
    'CREATE INDEX ix_inv_return_items_return ON inv_return_items(return_id)',
    '''
    CREATE TABLE inv_warranty_claims (
      id TEXT PRIMARY KEY,
      unit_id TEXT NOT NULL REFERENCES inv_units(id),
      invoice_id TEXT,
      status TEXT NOT NULL DEFAULT 'open'
        CHECK (status IN ('open', 'repaired', 'replaced', 'refunded', 'rejected')),
      opened_at TEXT NOT NULL,
      resolved_at TEXT,
      note TEXT,
      op_id TEXT,
      revision INTEGER NOT NULL DEFAULT 0
    )
    ''',
    'CREATE INDEX ix_inv_warranty_unit ON inv_warranty_claims(unit_id, opened_at)',
    'CREATE INDEX ix_inv_warranty_status ON inv_warranty_claims(status, opened_at)',
  ],
);

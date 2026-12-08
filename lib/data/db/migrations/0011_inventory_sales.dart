import '../migration.dart';

/// أساس CS6: المنتجات، الموردون/العملاء، الوحدات المسلسلة، أرصدة المخزون
/// بالمتوسط المرجح، حركات المخزون، وسجل التكلفة التاريخي.
///
/// - المبالغ المالية تُخزَّن كأعداد صحيحة بالميكرو-دينار (1 د.ع = 1,000,000)
///   لتفادي أخطاء تراكم الفاصلة العائمة؛ الكمية تبقى REAL لأنها قد تكون كسرية.
/// - باركود الصنف (`inv_products.barcode`) ليس هوية الجهاز؛ الوحدة المسلسلة
///   لها `serial` فريد و`mac` فريد إن وُجد.
/// - لا يمس أي جدول مالي أو مشتركين قائم.
final Migration migration0011InventorySales = Migration(
  version: 11,
  name: 'inventory_sales',
  statements: [
    '''
    CREATE TABLE inv_products (
      id TEXT PRIMARY KEY,
      name TEXT NOT NULL,
      category TEXT,
      barcode TEXT,
      unit TEXT NOT NULL DEFAULT 'piece',
      sale_price REAL NOT NULL DEFAULT 0,
      track_serials INTEGER NOT NULL DEFAULT 0,
      min_stock REAL NOT NULL DEFAULT 0,
      active INTEGER NOT NULL DEFAULT 1,
      revision INTEGER NOT NULL DEFAULT 0,
      created_at TEXT NOT NULL,
      updated_at TEXT NOT NULL
    )
    ''',
    '''
    CREATE UNIQUE INDEX ux_inv_products_barcode ON inv_products(barcode)
      WHERE barcode IS NOT NULL AND barcode <> ''
    ''',
    'CREATE INDEX ix_inv_products_name ON inv_products(name)',
    'CREATE INDEX ix_inv_products_category ON inv_products(category)',
    '''
    CREATE TABLE inv_suppliers (
      id TEXT PRIMARY KEY,
      name TEXT NOT NULL,
      phone TEXT,
      note TEXT,
      active INTEGER NOT NULL DEFAULT 1,
      revision INTEGER NOT NULL DEFAULT 0,
      created_at TEXT NOT NULL,
      updated_at TEXT NOT NULL
    )
    ''',
    '''
    CREATE TABLE inv_customers (
      id TEXT PRIMARY KEY,
      name TEXT NOT NULL,
      phone TEXT,
      note TEXT,
      active INTEGER NOT NULL DEFAULT 1,
      revision INTEGER NOT NULL DEFAULT 0,
      created_at TEXT NOT NULL,
      updated_at TEXT NOT NULL
    )
    ''',
    '''
    CREATE TABLE inv_units (
      id TEXT PRIMARY KEY,
      product_id TEXT NOT NULL REFERENCES inv_products(id),
      serial TEXT NOT NULL,
      mac TEXT,
      unit_cost_micro INTEGER NOT NULL,
      status TEXT NOT NULL DEFAULT 'inStock'
        CHECK (status IN ('inStock','sold','returned','damaged')),
      purchase_ref TEXT,
      sale_ref TEXT,
      warranty_start TEXT,
      warranty_end TEXT,
      revision INTEGER NOT NULL DEFAULT 0,
      created_at TEXT NOT NULL,
      updated_at TEXT NOT NULL
    )
    ''',
    'CREATE UNIQUE INDEX ux_inv_units_serial ON inv_units(serial)',
    '''
    CREATE UNIQUE INDEX ux_inv_units_mac ON inv_units(mac)
      WHERE mac IS NOT NULL AND mac <> ''
    ''',
    'CREATE INDEX ix_inv_units_product_status ON inv_units(product_id, status)',
    '''
    CREATE TABLE inv_stock (
      product_id TEXT PRIMARY KEY REFERENCES inv_products(id),
      quantity REAL NOT NULL DEFAULT 0,
      avg_cost_micro INTEGER NOT NULL DEFAULT 0,
      total_cost_micro INTEGER NOT NULL DEFAULT 0,
      updated_at TEXT NOT NULL
    )
    ''',
    '''
    CREATE TABLE inv_movements (
      id INTEGER PRIMARY KEY AUTOINCREMENT,
      product_id TEXT NOT NULL,
      unit_id TEXT,
      kind TEXT NOT NULL CHECK (kind IN ('in','out','adjust','return')),
      quantity REAL NOT NULL,
      unit_cost_micro INTEGER,
      total_cost_micro INTEGER,
      source TEXT NOT NULL,
      source_id TEXT,
      at TEXT NOT NULL,
      note TEXT
    )
    ''',
    'CREATE INDEX ix_inv_movements_product ON inv_movements(product_id, id)',
    'CREATE INDEX ix_inv_movements_source ON inv_movements(source, source_id)',
    '''
    CREATE TABLE inv_cost_history (
      id INTEGER PRIMARY KEY AUTOINCREMENT,
      product_id TEXT NOT NULL,
      unit_id TEXT,
      quantity REAL NOT NULL,
      unit_cost_micro INTEGER NOT NULL,
      avg_after_micro INTEGER NOT NULL,
      qty_after REAL NOT NULL,
      source TEXT NOT NULL,
      source_id TEXT,
      at TEXT NOT NULL
    )
    ''',
    'CREATE INDEX ix_inv_cost_product ON inv_cost_history(product_id, id)',
  ],
);

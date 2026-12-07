import '../migration.dart';

/// المخطط العلائقي الأول (Data Architecture 2.0).
///
/// قواعد التصميم:
/// - جدول واحد فقط يحمل المبالغ المالية: `transactions`. جداول
///   `payments/expenses/rebates` امتدادات 1:1 بلا أي عمود مبلغ.
/// - `raw_json` نسخة تدقيق ثابتة، وليس مصدراً متغيراً ثانياً.
/// - مفتاح العمليات الفريد يمنع التكرار، والمكرر التاريخي يبقى للمراجعة.
/// - القيم الأصلية (خاصة الوقت) تُحفظ كما هي؛ الأعمدة المطبّعة للفهرسة فقط.
final Migration migration0001Initial = Migration(
  version: 1,
  name: 'initial_relational_schema',
  statements: [
    // ───────── البيانات الوصفية والإعدادات ─────────
    '''
    CREATE TABLE db_meta (
      key TEXT PRIMARY KEY,
      value TEXT NOT NULL
    )
    ''',
    '''
    CREATE TABLE settings (
      key TEXT PRIMARY KEY,
      value_json TEXT NOT NULL,
      updated_at TEXT NOT NULL
    )
    ''',
    '''
    CREATE TABLE cache_entries (
      key TEXT PRIMARY KEY,
      value_json TEXT NOT NULL,
      updated_at TEXT NOT NULL
    )
    ''',
    '''
    CREATE TABLE app_documents (
      key TEXT PRIMARY KEY,
      value_json TEXT NOT NULL,
      updated_at TEXT NOT NULL
    )
    ''',

    // ───────── المشتركون والبوابة ─────────
    '''
    CREATE TABLE subscribers (
      id TEXT PRIMARY KEY,
      portal_subscription_id TEXT,
      username TEXT,
      name TEXT,
      phone TEXT,
      opening_debt REAL NOT NULL DEFAULT 0,
      ledger_adjust REAL NOT NULL DEFAULT 0,
      ledger_version INTEGER NOT NULL DEFAULT 0,
      legacy_debt REAL NOT NULL DEFAULT 0,
      suspended INTEGER NOT NULL DEFAULT 0 CHECK (suspended IN (0, 1)),
      legacy_seq INTEGER NOT NULL DEFAULT 0,
      raw_json TEXT NOT NULL,
      created_at TEXT NOT NULL DEFAULT '',
      updated_at TEXT NOT NULL DEFAULT ''
    )
    ''',
    'CREATE INDEX ix_sub_portal ON subscribers(portal_subscription_id)',
    'CREATE INDEX ix_sub_username ON subscribers(username)',
    'CREATE INDEX ix_sub_phone ON subscribers(phone)',
    'CREATE INDEX ix_sub_name ON subscribers(name)',
    '''
    CREATE TABLE portal_subscriptions (
      subscription_id TEXT PRIMARY KEY,
      customer_id TEXT,
      username TEXT,
      status TEXT,
      expires_at TEXT,
      has_active_session INTEGER,
      plan_name TEXT,
      raw_json TEXT NOT NULL,
      synced_at TEXT NOT NULL DEFAULT ''
    )
    ''',
    'CREATE INDEX ix_ps_expires ON portal_subscriptions(expires_at)',
    'CREATE INDEX ix_ps_username ON portal_subscriptions(username)',
    '''
    CREATE TABLE suspended_subscriptions (
      subscription_id TEXT PRIMARY KEY,
      suspended_at TEXT NOT NULL DEFAULT '',
      source TEXT
    )
    ''',

    // ───────── السجل المالي: المصدر الوحيد للمبالغ ─────────
    '''
    CREATE TABLE transactions (
      row_uid TEXT PRIMARY KEY,
      legacy_seq INTEGER NOT NULL,
      origin TEXT NOT NULL CHECK (origin IN ('legacy', 'new')),
      id TEXT NOT NULL DEFAULT '',
      op_id TEXT NOT NULL DEFAULT '',
      kind TEXT NOT NULL,
      raw_type TEXT NOT NULL DEFAULT '',
      amount REAL NOT NULL,
      occurred_at_raw TEXT,
      occurred_at_utc TEXT,
      subscriber_id TEXT,
      portal_subscription_id TEXT,
      source TEXT NOT NULL CHECK (source IN ('local', 'portal')),
      description TEXT,
      funding_account TEXT,
      archive_cycle_id TEXT,
      archive_subject TEXT,
      prior_debt_payment INTEGER,
      removed INTEGER NOT NULL DEFAULT 0,
      rebate_month TEXT,
      category TEXT,
      work_kind TEXT,
      work_month TEXT,
      work_ref TEXT,
      item_name TEXT,
      sale_price REAL,
      capital_part REAL,
      work_expense_category TEXT,
      work_subscriber TEXT,
      raw_json TEXT NOT NULL,
      created_at TEXT NOT NULL DEFAULT ''
    )
    ''',
    // يفرض التفرّد على الجديد فقط: المكرر التاريخي يُستورد ويُراجَع ولا يُرفض.
    '''
    CREATE UNIQUE INDEX ux_tx_new_op ON transactions(op_id)
      WHERE origin = 'new' AND op_id <> ''
    ''',
    'CREATE INDEX ix_tx_sub_time ON transactions(subscriber_id, occurred_at_utc)',
    'CREATE INDEX ix_tx_portal_time ON transactions(portal_subscription_id, occurred_at_utc)',
    'CREATE INDEX ix_tx_time ON transactions(occurred_at_utc)',
    'CREATE INDEX ix_tx_kind_time ON transactions(kind, occurred_at_utc)',
    'CREATE INDEX ix_tx_op ON transactions(op_id)',
    '''
    CREATE TABLE payments (
      transaction_uid TEXT PRIMARY KEY
        REFERENCES transactions(row_uid) ON DELETE RESTRICT,
      payment_subject TEXT,
      funding_account TEXT,
      received_from TEXT,
      collected_by TEXT,
      expected_debt REAL,
      archive_cycle_id TEXT
    )
    ''',
    '''
    CREATE TABLE expenses (
      transaction_uid TEXT PRIMARY KEY
        REFERENCES transactions(row_uid) ON DELETE RESTRICT,
      category TEXT,
      vendor TEXT,
      funding_account TEXT
    )
    ''',
    '''
    CREATE TABLE rebates (
      transaction_uid TEXT PRIMARY KEY
        REFERENCES transactions(row_uid) ON DELETE RESTRICT,
      rebate_month TEXT NOT NULL
    )
    ''',
    '''
    CREATE TABLE deleted_operations (
      row_uid TEXT PRIMARY KEY,
      deleted_id TEXT,
      op_id TEXT,
      source TEXT,
      at TEXT,
      raw_json TEXT NOT NULL
    )
    ''',
    'CREATE INDEX ix_deleted_ops_id ON deleted_operations(deleted_id)',
    '''
    CREATE TABLE deleted_operation_ids (
      value TEXT PRIMARY KEY
    )
    ''',

    // ───────── الديون والنوايا ─────────
    '''
    CREATE TABLE debt_basis (
      subscription_id TEXT PRIMARY KEY,
      base_amount REAL NOT NULL,
      cutoff_id INTEGER NOT NULL
    )
    ''',
    '''
    CREATE TABLE debt_mirror (
      subscription_id TEXT PRIMARY KEY,
      amount REAL NOT NULL
    )
    ''',
    '''
    CREATE TABLE debt_merge_policy (
      subscription_id TEXT PRIMARY KEY,
      policy TEXT NOT NULL CHECK (policy IN ('sum', 'customer'))
    )
    ''',
    '''
    CREATE TABLE debt_operations (
      op_key TEXT PRIMARY KEY,
      subscriber_id TEXT,
      added REAL NOT NULL,
      raw_json TEXT NOT NULL
    )
    ''',
    '''
    CREATE TABLE debt_intents (
      op_id TEXT PRIMARY KEY,
      subscriber_id TEXT NOT NULL,
      amount REAL NOT NULL,
      charge_note TEXT,
      pay_note TEXT,
      portal_cost REAL,
      paid INTEGER NOT NULL CHECK (paid IN (0, 1)),
      status TEXT NOT NULL CHECK (status IN ('pending', 'review', 'recovered', 'dismissed')),
      reason TEXT,
      source TEXT,
      end_before TEXT,
      confirmed_at TEXT,
      created_at TEXT NOT NULL,
      updated_at TEXT NOT NULL,
      raw_json TEXT NOT NULL
    )
    ''',
    'CREATE INDEX ix_intents_status ON debt_intents(status, created_at)',
    '''
    CREATE TABLE debt_service_exceptions (
      exception_key TEXT PRIMARY KEY,
      raw_json TEXT NOT NULL
    )
    ''',

    // ───────── دفتر المالك ─────────
    '''
    CREATE TABLE owner_entries (
      id TEXT PRIMARY KEY,
      kind TEXT NOT NULL,
      amount REAL NOT NULL,
      entry_date TEXT,
      note TEXT,
      voided TEXT,
      to_card TEXT,
      raw_json TEXT NOT NULL
    )
    ''',
    'CREATE INDEX ix_owner_kind ON owner_entries(kind, entry_date)',
    '''
    CREATE TABLE owner_documents (
      key TEXT PRIMARY KEY,
      value_json TEXT NOT NULL,
      updated_at TEXT NOT NULL
    )
    ''',

    // ───────── الأشهر والدورات المقفلة ─────────
    '''
    CREATE TABLE closed_periods (
      id TEXT PRIMARY KEY,
      op_id TEXT,
      kind TEXT NOT NULL CHECK (kind IN ('cycle', 'month', 'legacy')),
      month TEXT,
      cycle_from TEXT,
      cycle_to TEXT,
      closed_at TEXT NOT NULL,
      collected REAL,
      expenses REAL,
      portal_funding REAL,
      activation_costs REAL,
      activations INTEGER,
      activations_amount REAL,
      prior_debt_collected REAL,
      current_debt_collected REAL,
      rebate_received REAL,
      archived_debt_collected REAL,
      net_cash_flow REAL,
      previous_debt_collected REAL,
      subscription_net_flow REAL,
      owner_due REAL,
      owner_paid REAL,
      debt_total REAL,
      note TEXT,
      legacy INTEGER NOT NULL DEFAULT 0,
      raw_json TEXT NOT NULL
    )
    ''',
    '''
    CREATE UNIQUE INDEX ux_cp_op ON closed_periods(op_id)
      WHERE op_id IS NOT NULL AND op_id <> ''
    ''',
    'CREATE INDEX ix_cp_cycle ON closed_periods(cycle_from, cycle_to)',
    '''
    CREATE TABLE closed_period_debtors (
      period_id TEXT NOT NULL
        REFERENCES closed_periods(id) ON DELETE RESTRICT,
      subscriber_id TEXT NOT NULL,
      debt REAL NOT NULL,
      raw_json TEXT,
      PRIMARY KEY (period_id, subscriber_id)
    )
    ''',
    '''
    CREATE TABLE closed_period_uids (
      period_id TEXT NOT NULL
        REFERENCES closed_periods(id) ON DELETE RESTRICT,
      uid TEXT NOT NULL,
      PRIMARY KEY (period_id, uid)
    )
    ''',

    // ───────── سجل العمليات: أساس التزامن على مستوى العملية ─────────
    '''
    CREATE TABLE operations (
      op_id TEXT PRIMARY KEY,
      kind TEXT NOT NULL,
      status TEXT NOT NULL CHECK (status IN ('pending', 'committed', 'failed', 'needs_review')),
      source TEXT NOT NULL,
      subject_id TEXT,
      amount REAL,
      payload_hash TEXT NOT NULL,
      result_json TEXT,
      error TEXT,
      created_at TEXT NOT NULL,
      committed_at TEXT
    )
    ''',
    'CREATE INDEX ix_ops_status ON operations(status, created_at)',
    '''
    CREATE TABLE operation_conflicts (
      id INTEGER PRIMARY KEY AUTOINCREMENT,
      op_id TEXT NOT NULL,
      kind TEXT NOT NULL,
      local_json TEXT NOT NULL,
      remote_json TEXT,
      reason TEXT NOT NULL,
      status TEXT NOT NULL DEFAULT 'open' CHECK (status IN ('open', 'resolved', 'ignored')),
      created_at TEXT NOT NULL,
      resolved_at TEXT
    )
    ''',
    'CREATE INDEX ix_op_conflicts_status ON operation_conflicts(status, created_at)',

    // ───────── ONT والإشارة الضوئية ─────────
    '''
    CREATE TABLE ont_readings (
      id INTEGER PRIMARY KEY AUTOINCREMENT,
      subscriber_id TEXT,
      username TEXT NOT NULL,
      device_key TEXT,
      status TEXT,
      rx_power REAL,
      read_at TEXT NOT NULL,
      source TEXT NOT NULL
    )
    ''',
    'CREATE INDEX ix_ont_sub_at ON ont_readings(subscriber_id, read_at DESC)',
    'CREATE INDEX ix_ont_user_at ON ont_readings(username, read_at DESC)',
    '''
    CREATE TABLE ont_latest (
      subscriber_id TEXT PRIMARY KEY,
      username TEXT,
      device_key TEXT,
      status TEXT,
      rx_power REAL,
      read_at TEXT
    )
    ''',
    '''
    CREATE TABLE ont_archived_devices (
      id INTEGER PRIMARY KEY AUTOINCREMENT,
      subscriber_id TEXT,
      device_key TEXT,
      history_json TEXT NOT NULL,
      ended_at TEXT NOT NULL
    )
    ''',
    '''
    CREATE TABLE ont_tried (
      username TEXT PRIMARY KEY,
      tried_at TEXT NOT NULL
    )
    ''',

    // ───────── الواتساب ─────────
    '''
    CREATE TABLE wa_servers (
      id TEXT PRIMARY KEY,
      name TEXT,
      url TEXT,
      alt_url TEXT,
      role TEXT,
      last_good TEXT
    )
    ''',
    '''
    CREATE TABLE wa_rules (
      event_type TEXT PRIMARY KEY,
      config_json TEXT NOT NULL,
      updated_at TEXT NOT NULL
    )
    ''',
    '''
    CREATE TABLE wa_templates (
      event_type TEXT NOT NULL,
      variant_id TEXT NOT NULL,
      name TEXT,
      text TEXT NOT NULL,
      PRIMARY KEY (event_type, variant_id)
    )
    ''',
    '''
    CREATE TABLE wa_active_templates (
      event_type TEXT PRIMARY KEY,
      variant_id TEXT NOT NULL
    )
    ''',
    '''
    CREATE TABLE wa_consents (
      subscriber_id TEXT PRIMARY KEY,
      status TEXT NOT NULL,
      at TEXT,
      source TEXT
    )
    ''',
    '''
    CREATE TABLE wa_consent_history (
      id INTEGER PRIMARY KEY AUTOINCREMENT,
      subscriber_id TEXT,
      status TEXT,
      at TEXT,
      raw_json TEXT
    )
    ''',
    '''
    CREATE TABLE wa_stopped (
      subscriber_id TEXT PRIMARY KEY,
      at TEXT,
      reason TEXT
    )
    ''',
    '''
    CREATE TABLE wa_handled_events (
      event_id TEXT PRIMARY KEY,
      handled_at TEXT NOT NULL
    )
    ''',
    '''
    CREATE TABLE wa_comm_log (
      id INTEGER PRIMARY KEY AUTOINCREMENT,
      subscriber_id TEXT,
      event_type TEXT,
      status TEXT,
      at TEXT NOT NULL,
      body_hash TEXT,
      raw_json TEXT
    )
    ''',
    'CREATE INDEX ix_wa_comm ON wa_comm_log(subscriber_id, at DESC)',
    '''
    CREATE TABLE wa_outbox (
      op_id TEXT PRIMARY KEY,
      kind TEXT NOT NULL,
      payload_json TEXT NOT NULL,
      status TEXT,
      rejected INTEGER NOT NULL DEFAULT 0,
      error TEXT,
      created_at TEXT NOT NULL
    )
    ''',
    'CREATE INDEX ix_wa_outbox ON wa_outbox(rejected, created_at)',
    '''
    CREATE TABLE wa_revisions (
      subscriber_id TEXT PRIMARY KEY,
      rev INTEGER NOT NULL,
      fp TEXT,
      at TEXT,
      expires TEXT,
      debt REAL
    )
    ''',
    '''
    CREATE TABLE wa_op_review (
      id INTEGER PRIMARY KEY AUTOINCREMENT,
      raw_json TEXT NOT NULL,
      status TEXT
    )
    ''',

    // ───────── الإشعارات والتدقيق ─────────
    '''
    CREATE TABLE notification_log (
      id TEXT PRIMARY KEY,
      kind TEXT,
      ref TEXT,
      title TEXT,
      body TEXT,
      event_key TEXT,
      type TEXT,
      at TEXT NOT NULL,
      raw_json TEXT
    )
    ''',
    '''
    CREATE TABLE notification_seen (
      id TEXT PRIMARY KEY,
      at TEXT NOT NULL
    )
    ''',
    '''
    CREATE TABLE audit_corrections (
      id TEXT PRIMARY KEY,
      applied_at TEXT,
      raw_json TEXT NOT NULL
    )
    ''',
    '''
    CREATE TABLE reconciliation_rows (
      id INTEGER PRIMARY KEY AUTOINCREMENT,
      kind TEXT,
      subscriber_id TEXT,
      name TEXT,
      before_amount REAL,
      after_amount REAL,
      reason TEXT,
      at TEXT,
      raw_json TEXT
    )
    ''',
    '''
    CREATE TABLE merge_conflicts (
      id INTEGER PRIMARY KEY AUTOINCREMENT,
      kind TEXT,
      conflict_key TEXT,
      kept_json TEXT,
      other_json TEXT,
      at TEXT
    )
    ''',
    '''
    CREATE TABLE finance_reset_history (
      id TEXT PRIMARY KEY,
      raw_json TEXT NOT NULL
    )
    ''',

    // ───────── عروض جودة البيانات (قراءة فقط) ─────────
    '''
    CREATE VIEW dq_duplicate_portal_ids AS
      SELECT portal_subscription_id, COUNT(*) AS n
      FROM subscribers
      WHERE portal_subscription_id IS NOT NULL AND portal_subscription_id <> ''
      GROUP BY portal_subscription_id
      HAVING COUNT(*) > 1
    ''',
    '''
    CREATE VIEW dq_orphan_transactions AS
      SELECT row_uid, id, op_id, portal_subscription_id
      FROM transactions
      WHERE source = 'portal' AND portal_subscription_id LIKE 'local:%'
    ''',
    '''
    CREATE VIEW dq_no_id_transactions AS
      SELECT row_uid, legacy_seq, source
      FROM transactions
      WHERE id = '' AND op_id = ''
    ''',
  ],
);

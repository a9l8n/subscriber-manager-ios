'use strict';
// قاعدة بيانات SQLite دائمة: node:sqlite (المدمج بـ Node/Electron) أو better-sqlite3 كبديل بنفس الواجهة.
// كل كتابة متعددة الخطوات داخل معاملة ذرّية، ومخطط بإصدارات مع ترحيل تلقائي.

function openSqlite(file) {
  try {
    const { DatabaseSync } = require('node:sqlite');
    return { db: new DatabaseSync(file), backend: 'node:sqlite' };
  } catch (e) {
    // eslint-disable-next-line global-require
    const Better = require('better-sqlite3');
    return { db: new Better(file), backend: 'better-sqlite3' };
  }
}

const MIGRATIONS = [
  // v1
  `
  CREATE TABLE IF NOT EXISTS meta (key TEXT PRIMARY KEY, value TEXT);
  CREATE TABLE IF NOT EXISTS subscribers (
    id TEXT PRIMARY KEY,
    revision INTEGER NOT NULL,
    source_updated_at TEXT NOT NULL,
    data TEXT,
    deleted INTEGER NOT NULL DEFAULT 0,
    updated_at TEXT NOT NULL
  );
  CREATE TABLE IF NOT EXISTS sync_batches (batch_id TEXT PRIMARY KEY, result TEXT NOT NULL, at TEXT NOT NULL);
  CREATE TABLE IF NOT EXISTS messages (
    id TEXT PRIMARY KEY,
    idem_key TEXT NOT NULL UNIQUE,
    subscriber_id TEXT NOT NULL,
    event_type TEXT NOT NULL,
    rule_id TEXT,
    event_id TEXT,
    phone TEXT NOT NULL,
    text TEXT NOT NULL,
    status TEXT NOT NULL,
    hold_reason TEXT,
    error_code TEXT,
    error_message TEXT,
    scheduled_at TEXT NOT NULL,
    expires_at TEXT NOT NULL,
    source_updated_at TEXT NOT NULL,
    subscriber_revision INTEGER NOT NULL,
    validation_required INTEGER NOT NULL,
    dry_run INTEGER NOT NULL,
    max_data_age INTEGER NOT NULL,
    requires_portal INTEGER NOT NULL,
    created_at TEXT NOT NULL,
    updated_at TEXT NOT NULL,
    sent_at TEXT, delivered_at TEXT, read_at TEXT,
    provider_id TEXT,
    attempt INTEGER NOT NULL DEFAULT 1,
    seq INTEGER NOT NULL
  );
  CREATE INDEX IF NOT EXISTS ix_msg_status ON messages(status, scheduled_at);
  CREATE INDEX IF NOT EXISTS ix_msg_seq ON messages(seq);
  CREATE INDEX IF NOT EXISTS ix_msg_sub ON messages(subscriber_id);
  CREATE INDEX IF NOT EXISTS ix_msg_provider ON messages(provider_id);
  CREATE TABLE IF NOT EXISTS cancel_requests (request_id TEXT PRIMARY KEY, result TEXT NOT NULL, at TEXT NOT NULL);
  CREATE TABLE IF NOT EXISTS docs (kind TEXT PRIMARY KEY, version INTEGER NOT NULL, items TEXT NOT NULL, updated_at TEXT NOT NULL);
  `,
];

class Db {
  constructor(file) {
    const { db, backend } = openSqlite(file);
    this.db = db;
    this.backend = backend;
    this.db.exec('PRAGMA journal_mode=WAL; PRAGMA synchronous=FULL; PRAGMA foreign_keys=ON; PRAGMA busy_timeout=5000;');
    this.migrate();
  }

  migrate() {
    this.db.exec('CREATE TABLE IF NOT EXISTS schema_version (v INTEGER NOT NULL)');
    const row = this.db.prepare('SELECT v FROM schema_version').get();
    let v = row ? row.v : 0;
    if (!row) this.db.prepare('INSERT INTO schema_version (v) VALUES (0)').run();
    while (v < MIGRATIONS.length) {
      this.tx(() => {
        this.db.exec(MIGRATIONS[v]);
        v += 1;
        this.db.prepare('UPDATE schema_version SET v = ?').run(v);
      });
    }
    this.version = v;
  }

  /** معاملة ذرّية: كلها تنكتب أو ولا شي. */
  tx(fn) {
    if (this._inTx) return fn();
    this.db.exec('BEGIN IMMEDIATE');
    this._inTx = true;
    try {
      const r = fn();
      this.db.exec('COMMIT');
      return r;
    } catch (e) {
      try { this.db.exec('ROLLBACK'); } catch (_) { /* ignore */ }
      throw e;
    } finally {
      this._inTx = false;
    }
  }

  _st(sql) {
    if (!this._cache) this._cache = new Map();
    let st = this._cache.get(sql);
    if (!st) {
      st = this.db.prepare(sql);
      if (this._cache.size > 300) this._cache.clear();
      this._cache.set(sql, st);
    }
    return st;
  }

  get(sql, ...p) { return this._st(sql).get(...p); }
  all(sql, ...p) { return this._st(sql).all(...p); }
  run(sql, ...p) { return /^\s*VACUUM/i.test(sql) ? this.db.exec(sql) : this._st(sql).run(...p); }

  meta(key, def = null) {
    const r = this.get('SELECT value FROM meta WHERE key = ?', key);
    if (!r) return def;
    try { return JSON.parse(r.value); } catch (_) { return def; }
  }

  setMeta(key, value) {
    this.run('INSERT INTO meta(key, value) VALUES(?, ?) ON CONFLICT(key) DO UPDATE SET value = excluded.value',
      key, JSON.stringify(value));
  }

  /** رقم تسلسلي متزايد لكل تغيير برسالة (أساس الـ cursor). */
  nextSeq() {
    const n = (this.meta('seq', 0) || 0) + 1;
    this.setMeta('seq', n);
    return n;
  }

  close() { this._cache = null; try { this.db.close(); } catch (_) { /* ignore */ } }
}

module.exports = { Db };

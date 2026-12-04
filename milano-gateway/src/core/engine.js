'use strict';
const crypto = require('node:crypto');
const R = require('./rules');

const DEFAULTS = {
  paused: false,
  pauseReason: null,
  dryRunAll: false, // control/dry-run: كل الإرسال يصير محاكاة
  realSendingEnabled: false, // الإرسال الحقيقي متوقف افتراضياً حتى يفعّله المستخدم من البرنامج
  role: 'primary', // primary | backup
  maxStalenessMinutes: 720,
  quiet: { enabled: true, startMinutes: 22 * 60, endMinutes: 9 * 60 },
  limits: { perMinute: 6, perHour: 120 },
};

/**
 * محرك MILANO Connect Gateway: الطابور، التحقق، الإرسال، المزامنة، والتحكم — كله على SQLite.
 * - الحالة `sending` تنحفظ قبل استدعاء المزوّد؛ تعطل البرنامج أثناءها → `unknown` عند الإقلاع (ما تنعاد أبداً).
 * - قبول الرسالة (`queued/scheduled`) مو دليل إرسال؛ `sent/delivered/read` من تأكيدات المزوّد فقط.
 * - الإيقاف والدور (رئيسي/احتياطي) يبقون بعد إعادة التشغيل.
 */
class Engine {
  constructor(db, { now = () => Date.now(), provider = null, log = () => {} } = {}) {
    this.db = db;
    this.now = now;
    this.provider = provider;
    this.log = log;
    this.listeners = new Set();
    this._recoverCrashed();
  }

  // ───────── الإعدادات ─────────
  settings() {
    const s = { ...DEFAULTS };
    for (const k of Object.keys(DEFAULTS)) {
      const v = this.db.meta(`set.${k}`, undefined);
      if (v !== undefined && v !== null) s[k] = v;
    }
    if (this.db.meta('set.pauseReason', undefined) === null) s.pauseReason = null;
    return s;
  }

  setSetting(key, value) {
    if (!(key in DEFAULTS)) throw new Error(`unknown setting ${key}`);
    this.db.setMeta(`set.${key}`, value);
    this.emit('settings');
  }

  on(fn) { this.listeners.add(fn); return () => this.listeners.delete(fn); }
  emit(kind, data) { for (const f of this.listeners) { try { f(kind, data); } catch (_) { /* ignore */ } } }

  touch() { this.db.setMeta('lastActivityAt', R.iso(this.now())); }

  _recoverCrashed() {
    // رسالة كانت «تنرسل» لحظة التعطل/انقطاع الكهرباء: ما نعرف إذا وصلت → unknown، وما تنعاد تلقائياً.
    const rows = this.db.all("SELECT id FROM messages WHERE status = 'sending'");
    if (!rows.length) return;
    this.db.tx(() => {
      for (const r of rows) this._setStatus(r.id, 'unknown', { error_code: 'interrupted', error_message: 'انقطع البرنامج أثناء الإرسال' });
    });
    this.log('warn', `recovered ${rows.length} interrupted message(s) as unknown`);
  }

  _setStatus(id, status, extra = {}) {
    const cols = ['status = ?', 'updated_at = ?', 'seq = ?'];
    const vals = [status, R.iso(this.now()), this.db.nextSeq()];
    for (const [k, v] of Object.entries(extra)) { cols.push(`${k} = ?`); vals.push(v); }
    this.db.run(`UPDATE messages SET ${cols.join(', ')} WHERE id = ?`, ...vals, id);
  }

  // ───────── الرسائل ─────────
  enqueue(body, { whatsappState }) {
    const list = body && Array.isArray(body.messages) ? body.messages : null;
    if (!list) throw new R.ApiError(400, 'invalid_request', 'messages must be an array');
    if (list.length === 0) return { results: [] };
    if (list.length > 200) throw new R.ApiError(400, 'invalid_request', 'more than 200 messages in one batch');
    const msgs = list.map(R.normalizeIncoming);
    const keys = new Set(msgs.map((m) => m.idempotencyKey));
    if (keys.size !== msgs.length) throw new R.ApiError(400, 'invalid_request', 'duplicate idempotencyKey in batch');
    const s = this.settings();
    if (s.role !== 'primary') throw new R.ApiError(423, 'sending_paused', 'backup_role');
    if (s.paused) throw new R.ApiError(423, 'sending_paused', s.pauseReason || 'paused');
    const allDry = msgs.every((m) => m.dryRun) || s.dryRunAll;
    if (!allDry && !s.realSendingEnabled) {
      // الإرسال الحقيقي متوقف حتى يفعّله صاحب البرنامج من الحاسبة؛ التطبيق يحتفظ بالرسائل بصندوقه
      throw new R.ApiError(423, 'sending_paused', 'real_sending_disabled');
    }
    if (whatsappState !== 'connected' && !allDry) {
      throw new R.ApiError(503, 'whatsapp_unavailable', `whatsapp ${whatsappState}`);
    }
    const nowMs = this.now();
    const results = this.db.tx(() => {
      // التعارض يُفحص أولاً للدفعة كلها: الدفعة ذرّية (كلها أو ولا شي)
      for (const m of msgs) {
        const ex = this.db.get('SELECT text, dry_run FROM messages WHERE idem_key = ?', m.idempotencyKey);
        if (ex && (ex.text !== m.text || !!ex.dry_run !== m.dryRun)) {
          throw new R.ApiError(409, 'idempotency_conflict', 'same idempotencyKey with different content');
        }
      }
      const out = [];
      for (const m of msgs) {
        const ex = this.db.get('SELECT id, status FROM messages WHERE idem_key = ?', m.idempotencyKey);
        if (ex) { out.push({ idempotencyKey: m.idempotencyKey, id: ex.id, result: 'duplicate', status: ex.status }); continue; }
        const id = `msg_${crypto.randomBytes(6).toString('hex')}`;
        const status = R.parseTs(m.scheduledAt) > nowMs ? 'scheduled' : 'queued';
        const ts = R.iso(nowMs);
        this.db.run(`INSERT INTO messages (id, idem_key, subscriber_id, event_type, rule_id, event_id, phone, text, status,
          scheduled_at, expires_at, source_updated_at, subscriber_revision, validation_required, dry_run, max_data_age,
          requires_portal, created_at, updated_at, seq) VALUES (?,?,?,?,?,?,?,?,?,?,?,?,?,?,?,?,?,?,?,?)`,
        id, m.idempotencyKey, m.subscriberId, m.eventType, m.ruleId, m.eventId, m.phone, m.text, status,
        m.scheduledAt, m.expiresAt, m.sourceUpdatedAt, m.subscriberRevision, m.validationRequired ? 1 : 0,
        m.dryRun ? 1 : 0, m.maxDataAgeMinutes, m.requiresPortalData ? 1 : 0, ts, ts, this.db.nextSeq());
        out.push({ idempotencyKey: m.idempotencyKey, id, result: 'created', status });
      }
      return out;
    });
    this.touch();
    this.emit('messages');
    return { results };
  }

  _publicMessage(r, full = false) {
    const m = {
      id: r.id,
      idempotencyKey: r.idem_key,
      subscriberId: r.subscriber_id,
      eventType: r.event_type,
      ruleId: r.rule_id || '',
      eventId: r.event_id || '',
      status: r.status,
      holdReason: r.hold_reason || null,
      scheduledAt: r.scheduled_at,
      expiresAt: r.expires_at,
      createdAt: r.created_at,
      updatedAt: r.updated_at,
      sentAt: r.sent_at || null,
      deliveredAt: r.delivered_at || null,
      readAt: r.read_at || null,
      error: r.error_code ? { code: r.error_code, message: r.error_message || '' } : null,
      dryRun: !!r.dry_run,
      attempt: r.attempt,
    };
    if (full) { m.text = r.text; m.phone = r.phone; }
    return m;
  }

  /** قائمة تفاضلية بالـ cursor. بدون since: الأحدث تغيّراً أولاً. النص والهاتف ما يرجعون بالقائمة. */
  list(q = {}) {
    const limit = Math.max(1, Math.min(200, parseInt(q.limit, 10) || 100));
    const where = []; const p = [];
    let order = 'seq DESC';
    if (q.since) {
      const n = parseInt(String(q.since).replace(/^c_/, ''), 10);
      if (Number.isNaN(n)) throw new R.ApiError(400, 'invalid_request', 'invalid cursor');
      where.push('seq > ?'); p.push(n); order = 'seq ASC';
    }
    if (q.status) {
      if (!R.STATUSES.includes(q.status)) throw new R.ApiError(400, 'invalid_request', 'invalid status');
      where.push('status = ?'); p.push(q.status);
    }
    if (q.subscriberId) { where.push('subscriber_id = ?'); p.push(q.subscriberId); }
    if (q.eventType) { where.push('event_type = ?'); p.push(q.eventType); }
    if (q.from) { where.push('updated_at >= ?'); p.push(R.iso(R.parseTs(q.from) || 0)); }
    if (q.to) { where.push('updated_at <= ?'); p.push(R.iso(R.parseTs(q.to) || this.now())); }
    if (q.search) { where.push('(subscriber_id LIKE ? OR event_type LIKE ?)'); p.push(`%${q.search}%`, `%${q.search}%`); }
    const rows = this.db.all(`SELECT * FROM messages ${where.length ? `WHERE ${where.join(' AND ')}` : ''} ORDER BY ${order} LIMIT ?`, ...p, limit);
    const maxSeq = rows.reduce((a, r) => Math.max(a, r.seq), q.since ? parseInt(String(q.since).replace(/^c_/, ''), 10) : 0);
    const top = q.since ? maxSeq : (this.db.meta('seq', 0) || 0);
    return { items: rows.map((r) => this._publicMessage(r)), nextCursor: `c_${String(top).padStart(6, '0')}` };
  }

  getMessage(id) {
    const r = this.db.get('SELECT * FROM messages WHERE id = ?', id);
    if (!r) throw new R.ApiError(404, 'not_found', 'message not found');
    return this._publicMessage(r, true);
  }

  cancel(id) {
    return this.db.tx(() => {
      const r = this.db.get('SELECT status FROM messages WHERE id = ?', id);
      if (!r) throw new R.ApiError(404, 'not_found', 'message not found');
      if (!R.CANCELLABLE.has(r.status)) throw new R.ApiError(409, 'not_cancellable', `status is ${r.status}`);
      this._setStatus(id, 'cancelled', { error_code: 'cancelled', error_message: 'cancelled by app' });
      this.emit('messages');
      return { id, status: 'cancelled' };
    });
  }

  /** إعادة محاولة يدوية: failed فقط، وتمر بالتحقق من جديد عند الإرسال. */
  retry(id) {
    return this.db.tx(() => {
      const r = this.db.get('SELECT status, expires_at FROM messages WHERE id = ?', id);
      if (!r) throw new R.ApiError(404, 'not_found', 'message not found');
      if (r.status !== 'failed') throw new R.ApiError(409, 'not_retryable', `status is ${r.status}`);
      if (R.parseTs(r.expires_at) <= this.now()) throw new R.ApiError(409, 'not_retryable', 'message expired');
      if (this.settings().role !== 'primary') throw new R.ApiError(423, 'sending_paused', 'backup gateway');
      this.db.run('UPDATE messages SET attempt = attempt + 1 WHERE id = ?', id);
      this._setStatus(id, 'queued', { error_code: null, error_message: null, hold_reason: null });
      this.emit('messages');
      return { id, status: 'queued' };
    });
  }

  cancelBy(body) {
    const b = body || {};
    if (typeof b.requestId !== 'string' || !b.requestId) throw new R.ApiError(422, 'invalid_request', 'missing requestId');
    if (typeof b.subscriberId !== 'string' || !b.subscriberId) throw new R.ApiError(422, 'invalid_request', 'missing subscriberId');
    if (!Array.isArray(b.eventTypes) || !b.eventTypes.length) throw new R.ApiError(422, 'invalid_request', 'missing eventTypes');
    return this.db.tx(() => {
      const ex = this.db.get('SELECT result FROM cancel_requests WHERE request_id = ?', b.requestId);
      if (ex) return { requestId: b.requestId, cancelled: 0, result: 'duplicate' };
      const types = b.eventTypes.map(String);
      const rows = this.db.all(
        `SELECT id FROM messages WHERE subscriber_id = ? AND status IN ('scheduled','queued','held')
         AND event_type IN (${types.map(() => '?').join(',')})`, b.subscriberId, ...types);
      for (const r of rows) {
        this._setStatus(r.id, 'cancelled', { error_code: 'cancelled', error_message: String(b.reason || 'cancel_by') });
      }
      const res = { requestId: b.requestId, cancelled: rows.length, result: 'applied' };
      this.db.run('INSERT INTO cancel_requests (request_id, result, at) VALUES (?,?,?)', b.requestId, JSON.stringify(res), R.iso(this.now()));
      this.touch();
      this.emit('messages');
      return res;
    });
  }

  // ───────── التحكم ─────────
  pause(reason) {
    this.db.tx(() => { this.setSetting('paused', true); this.setSetting('pauseReason', reason ? String(reason) : 'emergency_stop'); });
    this.touch();
    return { paused: true };
  }

  resume() {
    this.db.tx(() => { this.setSetting('paused', false); this.setSetting('pauseReason', null); });
    this.touch();
    return { paused: false };
  }

  setDryRun(enabled) {
    this.db.tx(() => {
      if (!enabled && this.settings().dryRunAll) {
        const pending = this.db.all("SELECT id FROM messages WHERE dry_run = 0 AND status IN ('queued','scheduled','held','failed')");
        for (const { id } of pending) this._setStatus(id, 'cancelled', { error_code: 'simulation_ended' });
      }
      this.setSetting('dryRunAll', !!enabled);
    });
    this.emit('messages');
    return { dryRun: !!enabled };
  }

  /** الدور: «احتياطي» ما يقبل رسائل ولا يرسل. التحويل لـ«رئيسي» يدوي ويبدأ موقوفاً حتى ما يستأنف طابوراً قديماً. */
  setRole(role) {
    if (!['primary', 'backup'].includes(role)) throw new Error('invalid role');
    const cur = this.settings().role;
    if (cur === role) return;
    this.db.tx(() => {
      this.setSetting('role', role);
      if (role === 'primary') {
        // ما نستأنف طابوراً قديماً: أي رسالة معلّقة من قبل التبديل تنحجز للمراجعة
        const rows = this.db.all("SELECT id FROM messages WHERE status IN ('scheduled','queued')");
        for (const r of rows) this._setStatus(r.id, 'held', { hold_reason: 'validation_failed', error_message: 'role_changed' });
      }
    });
  }

  // ───────── المزامنة ─────────
  syncSubscribers(body) {
    const b = body || {};
    if (typeof b.batchId !== 'string' || !b.batchId) throw new R.ApiError(422, 'invalid_request', 'missing batchId');
    if (!Array.isArray(b.changes)) throw new R.ApiError(422, 'invalid_request', 'changes must be an array');
    if (b.changes.length > 200) throw new R.ApiError(400, 'invalid_request', 'more than 200 changes in one batch');
    const res = this.db.tx(() => {
      const prev = this.db.get('SELECT result FROM sync_batches WHERE batch_id = ?', b.batchId);
      if (prev) return JSON.parse(prev.result);
      const accepted = []; const conflicts = [];
      const nowIso = R.iso(this.now());
      for (const c of b.changes) {
        const id = c && typeof c.subscriberId === 'string' ? c.subscriberId : '';
        if (!id || !Number.isInteger(c.revision) || R.parseTs(c.sourceUpdatedAt) == null) {
          throw new R.ApiError(422, 'invalid_request', 'invalid change');
        }
        const cur = this.db.get('SELECT revision, source_updated_at, data, deleted FROM subscribers WHERE id = ?', id);
        if (cur && (c.revision <= cur.revision || R.parseTs(c.sourceUpdatedAt) < R.parseTs(cur.source_updated_at))) {
          conflicts.push({ subscriberId: id, serverRevision: cur.revision, serverSourceUpdatedAt: cur.source_updated_at, reason: c.revision <= cur.revision ? 'stale_revision' : 'stale_source' });
          continue;
        }
        const data = c.deleted ? null : (() => {
          const d = c.data && typeof c.data === 'object' ? c.data : {};
          // الحد الأدنى فقط — ما نخزن غير الحقول المعروفة
          return {
            name: typeof d.name === 'string' ? d.name : '',
            phone: typeof d.phone === 'string' ? d.phone : '',
            expiresAt: typeof d.expiresAt === 'string' ? d.expiresAt : null,
            portalDataAsOf: typeof d.portalDataAsOf === 'string' ? d.portalDataAsOf : null,
            currentDebt: typeof d.currentDebt === 'number' ? d.currentDebt : null,
            consent: R.normalizeConsent(d.consent),
            messagingStopped: d.messagingStopped === true,
          };
        })();
        const previous = cur?.data ? JSON.parse(cur.data) : null;
        const { portalDataAsOf: oldPortal, ...oldFields } = previous || {};
        if (previous && data && R.parseTs(oldPortal) != null &&
            (R.parseTs(data.portalDataAsOf) == null || R.parseTs(data.portalDataAsOf) < R.parseTs(oldPortal))) {
          // Preserve confirmed portal data without suppressing opt-outs or local debt changes.
          data.portalDataAsOf = oldPortal;
          data.expiresAt = previous.expiresAt;
        }
        const { portalDataAsOf, ...newFields } = data || {};
        const unchanged = previous && data && JSON.stringify(oldFields) === JSON.stringify(newFields);
        this.db.run(`INSERT INTO subscribers (id, revision, source_updated_at, data, deleted, updated_at) VALUES (?,?,?,?,?,?)
          ON CONFLICT(id) DO UPDATE SET revision = excluded.revision, source_updated_at = excluded.source_updated_at,
          data = excluded.data, deleted = excluded.deleted, updated_at = excluded.updated_at`,
        id, c.revision, R.iso(R.parseTs(c.sourceUpdatedAt)), data ? JSON.stringify(data) : null, c.deleted ? 1 : 0, nowIso);
        // الرسائل المعلّقة بمراجعة أقدم تتوقف حتى يعيد التطبيق بناءها أو إلغاءها (5.8)
        if (unchanged) {
          this.db.run(`UPDATE messages SET subscriber_revision = ? WHERE subscriber_id = ?
            AND subscriber_revision = ? AND validation_required = 1
            AND (status IN ('scheduled','queued') OR (status = 'held' AND hold_reason IN ('stale_data','stale_portal_data')))`,
          c.revision, id, cur.revision);
        } else {
          const old = this.db.all(`SELECT id FROM messages WHERE subscriber_id = ? AND status IN ('scheduled','queued')
            AND validation_required = 1 AND subscriber_revision < ?`, id, c.revision);
          for (const o of old) this._setStatus(o.id, 'held', { hold_reason: 'subscriber_changed' });
        }
        accepted.push({ subscriberId: id, revision: c.revision });
      }
      const wm = (this.db.meta('watermark', 0) || 0) + 1;
      this.db.setMeta('watermark', wm);
      if (accepted.length) this.db.setMeta('lastSyncAt', nowIso);
      this.db.setMeta('lastSyncResult', { accepted: accepted.length, rejected: conflicts.length, reasons: [...new Set(conflicts.map((c) => c.reason))] });
      const out = { batchId: b.batchId, accepted, conflicts, watermark: `w_${wm}` };
      this.db.run('INSERT INTO sync_batches (batch_id, result, at) VALUES (?,?,?)', b.batchId, JSON.stringify(out), nowIso);
      return out;
    });
    this.touch();
    this.emit('subscribers');
    this.emit('messages');
    return res;
  }

  subscriber(id) {
    const r = this.db.get('SELECT * FROM subscribers WHERE id = ?', id);
    if (!r) return null;
    return { id: r.id, revision: r.revision, sourceUpdatedAt: r.source_updated_at, deleted: !!r.deleted, data: r.data ? JSON.parse(r.data) : null, updatedAt: r.updated_at };
  }

  listSubscribers({ search = '', limit = 200, offset = 0 } = {}) {
    const p = []; let where = 'deleted = 0';
    if (search) { where += ' AND (id LIKE ? OR data LIKE ?)'; p.push(`%${search}%`, `%${search}%`); }
    const rows = this.db.all(`SELECT * FROM subscribers WHERE ${where} ORDER BY updated_at DESC LIMIT ? OFFSET ?`, ...p, limit, offset);
    const total = this.db.get(`SELECT COUNT(*) AS n FROM subscribers WHERE ${where}`, ...p).n;
    return { total, items: rows.map((r) => ({ id: r.id, revision: r.revision, sourceUpdatedAt: r.source_updated_at, updatedAt: r.updated_at, data: r.data ? JSON.parse(r.data) : null })) };
  }

  // ───────── القواعد والقوالب ─────────
  getDoc(kind) {
    const r = this.db.get('SELECT version, items FROM docs WHERE kind = ?', kind);
    return r ? { version: r.version, items: JSON.parse(r.items) } : { version: 0, items: [] };
  }

  putDoc(kind, body) {
    const b = body || {};
    if (!Number.isInteger(b.baseVersion) || !Array.isArray(b.items)) throw new R.ApiError(422, 'invalid_request', 'baseVersion and items required');
    return this.db.tx(() => {
      const cur = this.getDoc(kind);
      if (cur.version !== b.baseVersion) throw new R.ApiError(409, 'version_conflict', `server version is ${cur.version}`);
      const v = cur.version + 1;
      this.db.run(`INSERT INTO docs (kind, version, items, updated_at) VALUES (?,?,?,?)
        ON CONFLICT(kind) DO UPDATE SET version = excluded.version, items = excluded.items, updated_at = excluded.updated_at`,
      kind, v, JSON.stringify(b.items), R.iso(this.now()));
      return { version: v };
    });
  }

  // ───────── الحالة ─────────
  counts() {
    const out = {};
    for (const s of R.STATUSES) out[s] = 0;
    for (const r of this.db.all('SELECT status, COUNT(*) AS n FROM messages GROUP BY status')) out[r.status] = r.n;
    return out;
  }

  status({ whatsapp, version, capabilities }) {
    const s = this.settings();
    const src = this.db.get('SELECT MAX(source_updated_at) AS m FROM subscribers WHERE deleted = 0');
    const n = this.db.get('SELECT COUNT(*) AS n FROM subscribers WHERE deleted = 0').n;
    return {
      server: { name: 'MILANO Connect Gateway', version, time: R.iso(this.now()), role: s.role },
      whatsapp,
      sending: {
        paused: !!s.paused || s.role !== 'primary' || (!s.realSendingEnabled && !s.dryRunAll),
        reason: s.role !== 'primary' ? 'backup_role' : (s.paused ? s.pauseReason : ((!s.realSendingEnabled && !s.dryRunAll) ? 'real_sending_disabled' : null)),
        dryRun: !!s.dryRunAll,
        realSendingEnabled: !!s.realSendingEnabled,
      },
      queue: this.counts(),
      nextScheduledAt: this.db.get(`SELECT MIN(scheduled_at) AS at FROM messages
        WHERE status IN ('scheduled','queued') AND expires_at > ?`, R.iso(this.now())).at,
      sync: {
        lastSyncAt: this.db.meta('lastSyncAt', null),
        lastResult: this.db.meta('lastSyncResult', null),
        sourceUpdatedAt: src && src.m ? src.m : null,
        maxStalenessMinutes: s.maxStalenessMinutes,
        subscribers: n,
        watermark: `w_${this.db.meta('watermark', 0) || 0}`,
      },
      limits: {
        perMinute: s.limits.perMinute,
        perHour: s.limits.perHour,
        quietHours: { start: R.hhmm(s.quiet.startMinutes), end: R.hhmm(s.quiet.endMinutes), tz: 'Asia/Baghdad', enabled: !!s.quiet.enabled },
      },
      capabilities,
      lastActivityAt: this.db.meta('lastActivityAt', null),
    };
  }

  // ───────── العامل: الإرسال ─────────
  /**
   * دورة واحدة: انتهاء الصلاحية، الجدولة، ساعات الهدوء، الحدود، التحقق، ثم الإرسال.
   * [canSendReal]: جلسة واتساب متصلة والمزوّد جاهز.
   */
  async tick({ canSendReal }) {
    const nowMs = this.now();
    const nowIso = R.iso(nowMs);
    const s = this.settings();
    // 1) انتهت صلاحيتها قبل الإرسال → cancelled (expired)
    const expired = this.db.all(`SELECT id FROM messages WHERE status IN ('scheduled','queued','held') AND expires_at <= ?`, nowIso);
    if (expired.length) {
      this.db.tx(() => { for (const r of expired) this._setStatus(r.id, 'cancelled', { error_code: 'expired', error_message: 'expired' }); });
    }
    // 2) المجدولة اللي حان وقتها → queued
    const due = this.db.all("SELECT id FROM messages WHERE status = 'scheduled' AND scheduled_at <= ?", nowIso);
    if (due.length) this.db.tx(() => { for (const r of due) this._setStatus(r.id, 'queued'); });
    if (expired.length || due.length) this.emit('messages');

    if (s.role !== 'primary' || s.paused) return { sent: 0 };
    if (R.inQuietHours(nowMs, s.quiet)) return { sent: 0, quiet: true };

    let sent = 0;
    const batch = this.db.all("SELECT id FROM messages WHERE status = 'queued' ORDER BY scheduled_at ASC, seq ASC LIMIT 20");
    for (const { id } of batch) {
      const s = this.settings();
      const nowMs = this.now();
      if (s.role !== 'primary' || s.paused || R.inQuietHours(nowMs, s.quiet)) break;
      const r = this.db.get("SELECT * FROM messages WHERE id = ? AND status = 'queued'", id);
      if (!r) continue;
      if (R.parseTs(r.expires_at) <= nowMs) {
        this.db.tx(() => this._setStatus(id, 'cancelled', { error_code: 'expired' }));
        this.emit('messages');
        continue;
      }
      const dry = !!r.dry_run || !!s.dryRunAll;
      if (!dry) {
        if (!s.realSendingEnabled || !(typeof canSendReal === 'function' ? canSendReal() : canSendReal)) continue; // تبقى queued
        if (!this._withinLimits(s.limits, nowMs)) break;
      }
      const msg = {
        validationRequired: !!r.validation_required, subscriberRevision: r.subscriber_revision,
        maxDataAgeMinutes: r.max_data_age, requiresPortalData: !!r.requires_portal, eventType: r.event_type, phone: r.phone,
      };
      const reason = R.holdReason(msg, this.subscriber(r.subscriber_id), nowMs, s.maxStalenessMinutes);
      if (reason) {
        this.db.tx(() => this._setStatus(r.id, 'held', { hold_reason: reason }));
        this.emit('messages');
        continue;
      }
      if (dry) {
        this.db.tx(() => this._setStatus(r.id, 'simulated'));
        this.emit('messages');
        continue;
      }
      // «تنرسل» تنحفظ أولاً — إذا تعطل البرنامج بعدها تصير unknown ولا تنعاد
      this.db.tx(() => this._setStatus(r.id, 'sending'));
      this.emit('messages');
      try {
        const res = await this.provider.send(r.phone, r.text);
        if (!res?.id) {
          this.db.tx(() => this._setStatus(id, 'unknown', { error_code: 'uncertain' }));
        } else {
          this.db.tx(() => this._setStatus(id, 'sent', { sent_at: R.iso(this.now()), provider_id: String(res.id) }));
          sent += 1;
        }
        this._noteSend(nowMs);
      } catch (e) {
        const code = e && e.code ? String(e.code) : 'send_failed';
        if (code === 'uncertain') {
          this.db.tx(() => this._setStatus(r.id, 'unknown', { error_code: code, error_message: code }));
        } else {
          this.db.tx(() => this._setStatus(r.id, 'failed', { error_code: code, error_message: code }));
        }
        this.log('warn', `send ${r.id} failed: ${code}`);
      }
      this.touch();
      this.emit('messages');
    }
    return { sent };
  }

  _withinLimits(limits, nowMs) {
    const times = this.db.meta('sendTimes', []) || [];
    const recent = times.filter((t) => nowMs - t < 3600000);
    const lastMinute = recent.filter((t) => nowMs - t < 60000).length;
    return lastMinute < limits.perMinute && recent.length < limits.perHour;
  }

  _noteSend(nowMs) {
    const times = (this.db.meta('sendTimes', []) || []).filter((t) => nowMs - t < 3600000);
    times.push(nowMs);
    this.db.setMeta('sendTimes', times);
  }

  /** تأكيدات المزوّد (ack): delivered/read فقط بعد sent، وما نرجع لورا. */
  providerAck(providerId, ack) {
    const r = this.db.get('SELECT id, status FROM messages WHERE provider_id = ?', String(providerId));
    if (!r) return;
    const order = { sent: 1, delivered: 2, read: 3 };
    if (!(r.status in order) || !(ack in order) || order[ack] <= order[r.status]) return;
    const col = ack === 'delivered' ? 'delivered_at' : 'read_at';
    this.db.tx(() => this._setStatus(r.id, ack, { [col]: R.iso(this.now()) }));
    this.emit('messages');
  }
}

module.exports = { Engine, DEFAULTS };

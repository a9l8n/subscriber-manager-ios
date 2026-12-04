'use strict';
// ثوابت العقد وقواعد التحقق (MILANO-Connect-API-Final.md).

const STATUSES = ['scheduled', 'queued', 'held', 'sending', 'sent', 'delivered', 'read', 'failed', 'cancelled', 'simulated', 'unknown'];

const FINANCIAL = new Set([
  'expiry3d', 'expiry1d', 'expiryDay', 'afterExpiry', 'debtReminder', 'debtAdded', 'debtPartial', 'debtPaid',
  'archivedDebtPaid', 'renewal', 'extension', 'activation', 'promiseDue', 'serviceSuspended', 'serviceResumed',
]);
const PORTAL_DEPENDENT = new Set([
  'expiry3d', 'expiry1d', 'expiryDay', 'afterExpiry', 'renewal', 'extension', 'activation', 'serviceSuspended', 'serviceResumed',
]);
const BROADCAST = new Set(['broadcast']);
const EVENT_TYPES = new Set([...FINANCIAL, 'outage', 'restored', 'broadcast', 'notice']);

const CANCELLABLE = new Set(['scheduled', 'queued', 'held']);
const DONE = new Set(['sent', 'delivered', 'read']);

class ApiError extends Error {
  constructor(http, code, message) {
    super(message || code);
    this.http = http;
    this.code = code;
  }
}

const iso = (d) => new Date(d).toISOString();
function parseTs(v) {
  if (typeof v !== 'string' || !v) return null;
  const t = Date.parse(v);
  return Number.isNaN(t) ? null : t;
}

/** تحقق من رسالة واردة قبل قبولها بالطابور (أخطاء 400/422). يرجع نسخة مطبّعة. */
function normalizeIncoming(m) {
  const bad = (msg) => new ApiError(422, 'invalid_request', msg);
  if (!m || typeof m !== 'object') throw bad('message must be an object');
  const req = ['idempotencyKey', 'subscriberId', 'phone', 'text', 'eventType', 'eventId', 'scheduledAt', 'expiresAt', 'sourceUpdatedAt'];
  for (const k of req) {
    if (typeof m[k] !== 'string' || !m[k].trim()) throw bad(`missing ${k}`);
  }
  if (!Number.isInteger(m.subscriberRevision)) throw bad('missing subscriberRevision');
  if (!EVENT_TYPES.has(m.eventType)) throw bad('unknown eventType');
  const scheduled = parseTs(m.scheduledAt); const expires = parseTs(m.expiresAt); const src = parseTs(m.sourceUpdatedAt);
  if (scheduled == null || expires == null || src == null) throw bad('invalid timestamp');
  if (!/^\d{8,15}$/.test(m.phone)) throw bad('invalid phone');
  if (m.text.length > 4096) throw bad('text too long');
  const validationRequired = m.validationRequired !== false;
  const dryRun = m.dryRun === true;
  if (FINANCIAL.has(m.eventType) && !validationRequired) throw bad('financial messages require validation');
  if (dryRun !== m.idempotencyKey.startsWith('dry:')) throw bad('dry run key must start with dry: (and only then)');
  const requiresPortal = m.requiresPortalData === true;
  if (PORTAL_DEPENDENT.has(m.eventType) && !requiresPortal) throw bad('this event type depends on portal data');
  const maxAge = Number.isInteger(m.maxDataAgeMinutes) ? m.maxDataAgeMinutes : 720;
  if (validationRequired && maxAge <= 0) throw bad('invalid maxDataAgeMinutes');
  return {
    idempotencyKey: m.idempotencyKey,
    subscriberId: m.subscriberId,
    phone: m.phone,
    text: m.text,
    eventType: m.eventType,
    ruleId: typeof m.ruleId === 'string' ? m.ruleId : '',
    eventId: m.eventId,
    scheduledAt: iso(scheduled),
    expiresAt: iso(expires),
    sourceUpdatedAt: iso(src),
    subscriberRevision: m.subscriberRevision,
    validationRequired,
    dryRun,
    maxDataAgeMinutes: maxAge,
    requiresPortalData: requiresPortal,
  };
}

/** الموافقة: كائن {status,types,at,source} أو نص قديم. */
function normalizeConsent(c) {
  if (typeof c === 'string') return { status: c, types: [], at: null, source: '' };
  if (!c || typeof c !== 'object') return { status: 'unknown', types: [], at: null, source: '' };
  return {
    status: ['granted', 'denied', 'unknown'].includes(c.status) ? c.status : 'unknown',
    types: Array.isArray(c.types) ? c.types.map(String) : [],
    at: typeof c.at === 'string' ? c.at : null,
    source: typeof c.source === 'string' ? c.source : '',
  };
}

/**
 * التحقق قبل الإرسال بالترتيب الملزم بالعقد (5.2). يرجع سبب الحجز أو null.
 * [sub] = سجل المشترك من المزامنة {revision, sourceUpdatedAt, data}.
 */
function holdReason(msg, sub, nowMs, maxStalenessMinutes) {
  if (!msg.validationRequired) return null;
  if (!sub || sub.deleted) return 'no_subscriber_data';
  if (sub.revision !== msg.subscriberRevision) return 'subscriber_changed';
  const upd = parseTs(sub.sourceUpdatedAt);
  const limit = Math.min(msg.maxDataAgeMinutes, maxStalenessMinutes);
  if (upd == null || (nowMs - upd) / 60000 > limit) return 'stale_data';
  const data = sub.data || {};
  if (msg.requiresPortalData) {
    const p = parseTs(data.portalDataAsOf);
    if (p == null || (nowMs - p) / 60000 > msg.maxDataAgeMinutes) return 'stale_portal_data';
  }
  if (data.messagingStopped === true) return 'messaging_stopped';
  const consent = normalizeConsent(data.consent);
  if (consent.status === 'denied') return 'consent_denied';
  if (consent.status !== 'granted' || !consent.types.includes(msg.eventType)) return 'consent_required';
  if (String(data.phone || '') !== msg.phone) return 'phone_mismatch';
  return null;
}

/** ساعات الهدوء بتوقيت بغداد (UTC+3 ثابت). */
const BAGHDAD_OFFSET_MIN = 180;
function baghdadMinutes(ms) {
  const d = new Date(ms + BAGHDAD_OFFSET_MIN * 60000);
  return d.getUTCHours() * 60 + d.getUTCMinutes();
}
function inQuietHours(ms, q) {
  if (!q || !q.enabled) return false;
  const s = q.startMinutes; const e = q.endMinutes;
  if (s === e) return false;
  const m = baghdadMinutes(ms);
  return s < e ? (m >= s && m < e) : (m >= s || m < e);
}
function hhmm(min) {
  return `${String(Math.floor(min / 60)).padStart(2, '0')}:${String(min % 60).padStart(2, '0')}`;
}

module.exports = {
  STATUSES, FINANCIAL, PORTAL_DEPENDENT, BROADCAST, EVENT_TYPES, CANCELLABLE, DONE,
  ApiError, iso, parseTs, normalizeIncoming, normalizeConsent, holdReason, inQuietHours, baghdadMinutes, hhmm,
};

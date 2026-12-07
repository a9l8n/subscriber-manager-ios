'use strict';
const fs = require('node:fs');
const os = require('node:os');
const path = require('node:path');
const { Db } = require('../src/core/db');
const { Engine } = require('../src/core/engine');
const { FakeProvider } = require('../src/providers/fake');

const T0 = Date.parse('2026-12-03T07:00:00Z'); // 10:00 بغداد — خارج ساعات الهدوء

function tmpDir(tag = 'gw') { return fs.mkdtempSync(path.join(os.tmpdir(), `milano-${tag}-`)); }

function clock(start = T0) {
  const c = { t: start, now: () => c.t, add: (ms) => { c.t += ms; } };
  return c;
}

function setup({ real = true, state = 'connected', at = T0, file } = {}) {
  const dir = tmpDir();
  const c = clock(at);
  const db = new Db(file || path.join(dir, 'gateway.db'));
  const provider = new FakeProvider({ state });
  const engine = new Engine(db, { now: c.now, provider });
  if (real) engine.setSetting('realSendingEnabled', true);
  return { dir, c, db, provider, engine };
}

const iso = (ms) => new Date(ms).toISOString();

function sub(id, rev, at, extra = {}) {
  return {
    subscriberId: id, revision: rev, sourceUpdatedAt: iso(at),
    data: {
      name: 'تجربة', phone: '9647700000001', expiresAt: iso(at + 3 * 86400000), portalDataAsOf: iso(at),
      currentDebt: 35000, consent: { status: 'granted', types: ['debtReminder', 'expiry1d', 'expiry3d', 'renewal'], at: iso(at - 86400000), source: 'بالمكتب' },
      messagingStopped: false, ...extra,
    },
  };
}

function msg(key, extra = {}, at = T0) {
  return {
    idempotencyKey: key, subscriberId: 'p_1', phone: '9647700000001', text: `نص ${key}`,
    eventType: 'debtReminder', ruleId: 'rule_debt', eventId: key,
    scheduledAt: iso(at), expiresAt: iso(at + 8 * 3600000), sourceUpdatedAt: iso(at - 60000),
    subscriberRevision: 1, validationRequired: true, dryRun: false, maxDataAgeMinutes: 720, requiresPortalData: false,
    ...extra,
  };
}

module.exports = { T0, tmpDir, clock, setup, sub, msg, iso };

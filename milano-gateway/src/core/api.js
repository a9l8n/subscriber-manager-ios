'use strict';
const crypto = require('node:crypto');
const R = require('./rules');
const { isAllowedRemote } = require('./net');

const MAX_BODY = 4 * 1024 * 1024;

function sha256(s) { return crypto.createHash('sha256').update(String(s)).digest(); }

/** مقارنة المفتاح بزمن ثابت مقابل البصمة المحفوظة (الخادم ما يعرف المفتاح نفسه، بس بصمته). */
function tokenMatches(header, tokenHash) {
  if (!tokenHash) return false;
  const m = /^Bearer\s+(\S+)$/i.exec(String(header || ''));
  if (!m) return false;
  const a = sha256(m[1]);
  const b = Buffer.from(tokenHash, 'hex');
  return b.length === a.length && crypto.timingSafeEqual(a, b);
}

function send(res, code, obj) {
  const body = JSON.stringify(obj);
  res.writeHead(code, {
    'Content-Type': 'application/json; charset=utf-8',
    'Content-Length': Buffer.byteLength(body),
    'Cache-Control': 'no-store',
    'X-Content-Type-Options': 'nosniff',
  });
  res.end(body);
}

function err(res, http, code, message) { send(res, http, { error: { code, message } }); }

function readBody(req) {
  return new Promise((resolve, reject) => {
    let size = 0; const chunks = [];
    req.on('data', (c) => {
      size += c.length;
      if (size > MAX_BODY) { reject(new R.ApiError(413, 'invalid_request', 'body too large')); req.destroy(); return; }
      chunks.push(c);
    });
    req.on('end', () => {
      if (!chunks.length) return resolve({});
      try { resolve(JSON.parse(Buffer.concat(chunks).toString('utf8'))); } catch (_) { reject(new R.ApiError(400, 'invalid_request', 'invalid JSON')); }
    });
    req.on('error', reject);
  });
}

/**
 * معالج HTTP لعقد MILANO Connect v1.
 * ctx: { engine, whatsapp(): {state, since, account}, tokenHash(): hex, version, capabilities(): [], log(level,msg) }
 */
function createApi(ctx) {
  const fails = new Map(); // محاولات مصادقة فاشلة لكل IP (حماية من التخمين)

  function blocked(ip) {
    const f = fails.get(ip);
    return f && f.n >= 20 && Date.now() - f.t < 10 * 60000;
  }
  function noteFail(ip) {
    const f = fails.get(ip) || { n: 0, t: Date.now() };
    if (Date.now() - f.t > 10 * 60000) { f.n = 0; f.t = Date.now(); }
    f.n += 1; fails.set(ip, f);
  }

  return async function handle(req, res) {
    const ip = req.socket.remoteAddress;
    if (!isAllowedRemote(ip)) { req.socket.destroy(); return; }
    const url = new URL(req.url, 'http://x');
    const p = url.pathname.replace(/\/+$/, '') || '/';
    if (p === '/' || p === '/health') {
      // بدون مصادقة وبدون أي بيانات: فقط حتى أداة التشخيص تعرف إن البرنامج شغّال
      return send(res, 200, { ok: true, name: 'MILANO Connect Gateway' });
    }
    if (!p.startsWith('/api/v1/')) return err(res, 404, 'not_found', 'not found');
    if (blocked(ip)) return err(res, 403, 'auth_invalid', 'too many attempts');
    if (!tokenMatches(req.headers.authorization, ctx.tokenHash())) {
      noteFail(ip);
      ctx.log('warn', `auth rejected from ${ip} ${req.method} ${p}`);
      return err(res, 401, 'auth_invalid', 'invalid token');
    }
    fails.delete(ip);
    const E = ctx.engine;
    const m = req.method;
    try {
      let mm;
      if (m === 'GET' && p === '/api/v1/status') {
        return send(res, 200, E.status({ whatsapp: ctx.whatsapp(), version: ctx.version, capabilities: ctx.capabilities() }));
      }
      if (p === '/api/v1/messages' && m === 'POST') {
        const body = await readBody(req);
        return send(res, 200, E.enqueue(body, { whatsappState: ctx.whatsapp().state }));
      }
      if (p === '/api/v1/messages' && m === 'GET') {
        return send(res, 200, E.list(Object.fromEntries(url.searchParams)));
      }
      if (p === '/api/v1/messages/cancel-by' && m === 'POST') {
        return send(res, 200, E.cancelBy(await readBody(req)));
      }
      if ((mm = /^\/api\/v1\/messages\/([A-Za-z0-9_-]{1,64})$/.exec(p)) && m === 'GET') {
        return send(res, 200, E.getMessage(mm[1]));
      }
      if ((mm = /^\/api\/v1\/messages\/([A-Za-z0-9_-]{1,64})\/cancel$/.exec(p)) && m === 'POST') {
        return send(res, 200, E.cancel(mm[1]));
      }
      if ((mm = /^\/api\/v1\/messages\/([A-Za-z0-9_-]{1,64})\/retry$/.exec(p)) && m === 'POST') {
        return send(res, 200, E.retry(mm[1]));
      }
      if (p === '/api/v1/control/pause' && m === 'POST') {
        const b = await readBody(req);
        ctx.log('warn', `pause requested: ${String(b.reason || '')}`);
        return send(res, 200, E.pause(b.reason));
      }
      if (p === '/api/v1/control/resume' && m === 'POST') {
        await readBody(req);
        ctx.log('warn', 'resume requested');
        return send(res, 200, E.resume());
      }
      if (p === '/api/v1/control/dry-run' && m === 'POST') {
        const b = await readBody(req);
        if (typeof b.enabled !== 'boolean') throw new R.ApiError(422, 'invalid_request', 'enabled must be boolean');
        return send(res, 200, E.setDryRun(b.enabled));
      }
      if (p === '/api/v1/sync/subscribers' && m === 'POST') {
        return send(res, 200, E.syncSubscribers(await readBody(req)));
      }
      if ((mm = /^\/api\/v1\/sync\/(rules|templates)$/.exec(p))) {
        if (m === 'GET') return send(res, 200, E.getDoc(mm[1]));
        if (m === 'PUT') return send(res, 200, E.putDoc(mm[1], await readBody(req)));
      }
      return err(res, 404, 'not_found', 'not found');
    } catch (e) {
      if (e instanceof R.ApiError) return err(res, e.http, e.code, e.message);
      ctx.log('error', `api ${m} ${p}: ${e && e.stack ? e.stack.split('\n').slice(0, 3).join(' | ') : e}`);
      return err(res, 500, 'server_error', 'internal error');
    }
  };
}

module.exports = { createApi, tokenMatches, sha256 };

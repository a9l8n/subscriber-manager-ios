'use strict';
const fs = require('node:fs');
const path = require('node:path');
const crypto = require('node:crypto');
const { Db } = require('./db');

const MAGIC = Buffer.from('MILANOBK1');

/**
 * نسخة احتياطية مشفّرة (AES-256-GCM) لقاعدة البيانات. المفتاح محمي بـ DPAPI بالعملية الرئيسية
 * (safeStorage) وما ينكتب بالسجل. الملف ما ينفتح بدون نفس حساب ويندوز.
 */
function createBackup(db, key, outDir) {
  if (!key || key.length !== 32) throw new Error('backup key missing');
  fs.mkdirSync(outDir, { recursive: true });
  const stamp = new Date().toISOString().replace(/[:.]/g, '-');
  const tmp = path.join(outDir, `.tmp-${stamp}.db`);
  db.run(`VACUUM INTO '${tmp.replace(/'/g, "''")}'`);
  const plain = fs.readFileSync(tmp);
  fs.rmSync(tmp, { force: true });
  const iv = crypto.randomBytes(12);
  const c = crypto.createCipheriv('aes-256-gcm', key, iv);
  const enc = Buffer.concat([c.update(plain), c.final()]);
  const file = path.join(outDir, `milano-gateway-${stamp}.mbk`);
  fs.writeFileSync(file, Buffer.concat([MAGIC, iv, c.getAuthTag(), enc]), { mode: 0o600 });
  return { file, bytes: fs.statSync(file).size };
}

/** فك النسخة لملف مؤقت والتحقق منها (سلامة + جداول) قبل الاستبدال. */
function decryptBackup(file, key, tmpDir) {
  const buf = fs.readFileSync(file);
  if (!buf.subarray(0, MAGIC.length).equals(MAGIC)) throw new Error('ملف مو نسخة MILANO');
  const iv = buf.subarray(MAGIC.length, MAGIC.length + 12);
  const tag = buf.subarray(MAGIC.length + 12, MAGIC.length + 28);
  const d = crypto.createDecipheriv('aes-256-gcm', key, iv);
  d.setAuthTag(tag);
  let plain;
  try { plain = Buffer.concat([d.update(buf.subarray(MAGIC.length + 28)), d.final()]); } catch (_) {
    throw new Error('النسخة تالفة أو مأخوذة من حساب/حاسبة ثانية');
  }
  fs.mkdirSync(tmpDir, { recursive: true });
  const out = path.join(tmpDir, `restore-${Date.now()}.db`);
  fs.writeFileSync(out, plain, { mode: 0o600 });
  const probe = new Db(out);
  try {
    const ok = probe.get('PRAGMA integrity_check');
    const v = ok && Object.values(ok)[0];
    if (v !== 'ok') throw new Error('فحص السلامة فشل');
    probe.get('SELECT COUNT(*) AS n FROM messages');
    probe.get('SELECT COUNT(*) AS n FROM subscribers');
  } finally { probe.close(); }
  return out;
}

/** استبدال قاعدة البيانات (بعد إغلاقها) بالنسخة المفكوكة. القديمة تنحفظ جنبها احتياطاً. */
function swapDatabase(dbFile, restoredFile) {
  const prev = `${dbFile}.before-restore`;
  for (const ext of ['-wal', '-shm']) fs.rmSync(dbFile + ext, { force: true });
  if (fs.existsSync(dbFile)) fs.renameSync(dbFile, prev);
  fs.renameSync(restoredFile, dbFile);
  return prev;
}

function listBackups(dir) {
  try {
    return fs.readdirSync(dir).filter((f) => f.endsWith('.mbk')).sort().reverse()
      .map((f) => ({ file: path.join(dir, f), name: f, bytes: fs.statSync(path.join(dir, f)).size }));
  } catch (_) { return []; }
}

function pruneBackups(dir, keep = 14) {
  const all = listBackups(dir);
  for (const b of all.slice(keep)) fs.rmSync(b.file, { force: true });
}

module.exports = { createBackup, decryptBackup, swapDatabase, listBackups, pruneBackups };

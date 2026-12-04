'use strict';
const test = require('node:test');
const assert = require('node:assert/strict');
const fs = require('node:fs');
const path = require('node:path');
const crypto = require('node:crypto');
const { Db } = require('../src/core/db');
const B = require('../src/core/backup');
const { setup, sub, msg, T0 } = require('./helpers');

test('نسخة احتياطية مشفّرة واسترجاع كامل، ومفتاح غلط يُرفض', () => {
  const { engine, db, dir } = setup();
  engine.syncSubscribers({ batchId: 'b', changes: [sub('p_1', 1, T0 - 1000)] });
  engine.enqueue({ messages: [msg('k1')] }, { whatsappState: 'connected' });
  engine.pause('emergency_stop');
  const key = crypto.randomBytes(32);
  const { file } = B.createBackup(db, key, path.join(dir, 'backups'));
  const raw = fs.readFileSync(file);
  assert.ok(!raw.includes(Buffer.from('نص k1')), 'النص مشفّر داخل النسخة');
  assert.ok(!raw.includes(Buffer.from('9647700000001')), 'الأرقام مشفّرة');
  // نغيّر القاعدة بعد النسخة
  engine.syncSubscribers({ batchId: 'b2', changes: [sub('p_2', 1, T0)] });
  assert.throws(() => B.decryptBackup(file, crypto.randomBytes(32), path.join(dir, 'tmp')));
  const restored = B.decryptBackup(file, key, path.join(dir, 'tmp'));
  db.close();
  const dbFile = path.join(dir, 'gateway.db');
  B.swapDatabase(dbFile, restored);
  const db2 = new Db(dbFile);
  assert.equal(db2.get('SELECT COUNT(*) AS n FROM subscribers').n, 1);
  assert.equal(db2.get("SELECT COUNT(*) AS n FROM messages WHERE idem_key='k1'").n, 1);
  assert.equal(db2.meta('set.paused'), true, 'الإيقاف محفوظ بالنسخة');
  assert.equal(B.listBackups(path.join(dir, 'backups')).length, 1);
  db2.close();
});

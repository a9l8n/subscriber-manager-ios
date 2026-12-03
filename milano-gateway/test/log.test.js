'use strict';
const test = require('node:test');
const assert = require('node:assert/strict');
const fs = require('node:fs');
const path = require('node:path');
const { Logger, redact } = require('../src/core/log');
const { tmpDir } = require('./helpers');

test('السجل يخفي المفاتيح والأرقام ويقصّ النصوص', () => {
  const r = redact('auth Bearer abcDEF123456789xyz token=SECRETVALUE phone 9647712345678 ' + 'ن'.repeat(500));
  assert.ok(!r.includes('abcDEF123456789xyz'));
  assert.ok(!r.includes('SECRETVALUE'));
  assert.ok(!r.includes('9647712345678'));
  assert.ok(r.includes('678'));
  assert.ok(r.length <= 401);
});

test('تدوير ملفات السجل', () => {
  const dir = tmpDir('log');
  const l = new Logger(dir, { maxBytes: 2000, keep: 3 });
  for (let i = 0; i < 200; i += 1) l.info(`line ${i} ${'x'.repeat(50)}`);
  const files = fs.readdirSync(dir);
  assert.ok(files.includes('gateway.log'));
  assert.ok(files.includes('gateway.log.1'));
  assert.ok(!files.includes('gateway.log.5'));
  assert.ok(fs.statSync(path.join(dir, 'gateway.log')).size <= 2200);
});

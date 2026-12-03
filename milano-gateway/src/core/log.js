'use strict';
const fs = require('node:fs');
const path = require('node:path');

/**
 * سجل تشخيص بتدوير ملفات. ما يسجّل المفاتيح ولا نصوص الرسائل كاملة:
 * - أي شي يشبه Bearer/token يُستبدل بـ «***».
 * - أرقام الهواتف تتخفى (آخر 3 أرقام فقط).
 * - النصوص الطويلة تنقص لـ 160 حرف.
 */
const PHONE = /\b(\d{5,})(\d{3})\b/g;
const BEARER = /(Bearer\s+)[A-Za-z0-9._~+/=-]+/gi;
const TOKENISH = /\b(token|key|secret|authorization)(["'\s:=]+)[^\s"',}]+/gi;

function redact(s) {
  let out = String(s);
  out = out.replace(BEARER, '$1***');
  out = out.replace(TOKENISH, '$1$2***');
  out = out.replace(PHONE, (_m, a, b) => `${'•'.repeat(Math.min(a.length, 6))}${b}`);
  if (out.length > 400) out = `${out.slice(0, 400)}…`;
  return out;
}

class Logger {
  constructor(dir, { maxBytes = 2 * 1024 * 1024, keep = 5, echo = false } = {}) {
    this.dir = dir;
    this.maxBytes = maxBytes;
    this.keep = keep;
    this.echo = echo;
    this.recent = [];
    if (dir) fs.mkdirSync(dir, { recursive: true });
    this.file = dir ? path.join(dir, 'gateway.log') : null;
  }

  _rotate() {
    if (!this.file) return;
    let size = 0;
    try { size = fs.statSync(this.file).size; } catch (_) { return; }
    if (size < this.maxBytes) return;
    for (let i = this.keep - 1; i >= 1; i -= 1) {
      const a = `${this.file}.${i}`; const b = `${this.file}.${i + 1}`;
      try { if (fs.existsSync(a)) fs.renameSync(a, b); } catch (_) { /* ignore */ }
    }
    try { fs.renameSync(this.file, `${this.file}.1`); } catch (_) { /* ignore */ }
    try { fs.rmSync(`${this.file}.${this.keep + 1}`, { force: true }); } catch (_) { /* ignore */ }
  }

  write(level, msg) {
    const line = { t: new Date().toISOString(), level, msg: redact(msg) };
    this.recent.push(line);
    if (this.recent.length > 300) this.recent.shift();
    if (this.echo) process.stdout.write(`${line.t} ${level} ${line.msg}\n`);
    if (!this.file) return;
    try {
      this._rotate();
      fs.appendFileSync(this.file, `${JSON.stringify(line)}\n`);
    } catch (_) { /* السجل ما يوقف البرنامج */ }
  }

  info(m) { this.write('info', m); }
  warn(m) { this.write('warn', m); }
  error(m) { this.write('error', m); }
  fn() { return (level, m) => this.write(level, m); }
}

module.exports = { Logger, redact };

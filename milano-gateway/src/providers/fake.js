'use strict';
const crypto = require('node:crypto');
const { Provider, SendError } = require('./base');

/**
 * مزوّد اختبار فقط (ما يرسل لأي أحد): يُستعمل باختبارات الجودة والتشغيل الذاتي بالـ CI.
 * ما يتفعل بالبرنامج المثبّت إلا بمتغير البيئة MILANO_FAKE_PROVIDER=1.
 */
class FakeProvider extends Provider {
  constructor({ state = 'connected', account = '9647700000000' } = {}) {
    super();
    this.sent = [];
    this.failNext = null;
    this.delayMs = 0;
    this.setState(state, { account, force: true });
  }

  get kind() { return 'fake'; }
  get receipts() { return { delivery: true, read: true }; }

  async send(phone, text) {
    if (this.info.state !== 'connected') throw new SendError('not_connected');
    if (this.delayMs) await new Promise((r) => setTimeout(r, this.delayMs));
    if (this.failNext) { const c = this.failNext; this.failNext = null; throw new SendError(c, `fake ${c}`); }
    const id = `fake_${crypto.randomBytes(5).toString('hex')}`;
    this.sent.push({ id, phone, text });
    if (process.env.MILANO_FAKE_SENT_LOG) {
      // سجل اختبار فقط: يثبت كم مرة انرسلت كل رسالة فعلاً (لاختبار عدم التكرار بعد التعطل)
      require('node:fs').appendFileSync(process.env.MILANO_FAKE_SENT_LOG, `${JSON.stringify({ id, phone, text })}\n`);
    }
    return { id };
  }

  ack(id, kind) { this.emit('ack', id, kind); }
}

module.exports = { FakeProvider };

'use strict';
const { EventEmitter } = require('node:events');

/**
 * واجهة مزوّد الإرسال. البرنامج ما يعرف غير هاي الواجهة، فيصير تبديل واتساب ويب
 * بـ WhatsApp Business API الرسمي لاحقاً بدون تغيير المحرك أو العقد.
 * الأحداث: 'state' ({state, since, account, detail}), 'qr' (dataUrl|null), 'ack' (providerId, 'delivered'|'read').
 * send(phone, text) → {id}. أخطاء send تحمل code:
 *   - 'not_on_whatsapp' / 'not_connected' / 'invalid_phone' → أكيد ما انرسلت (failed)
 *   - 'uncertain' → يمكن انرسلت (unknown، ما تنعاد أبداً)
 */
class Provider extends EventEmitter {
  constructor() {
    super();
    this.info = { state: 'disconnected', since: new Date().toISOString(), account: null, detail: null };
    this.qr = null;
  }

  get kind() { return 'base'; }
  get receipts() { return { delivery: false, read: false }; }

  setState(state, extra = {}) {
    if (this.info.state === state && !extra.force) {
      Object.assign(this.info, extra);
      return;
    }
    this.info = { ...this.info, ...extra, state, since: new Date().toISOString() };
    delete this.info.force;
    if (state !== 'qr_required') { this.qr = null; this.emit('qr', null); }
    this.emit('state', this.status());
  }

  status() { return { state: this.info.state, since: this.info.since, account: this.info.account || null }; }
  detail() { return this.info.detail || null; }
  async start() {}
  async stop() {}
  async logout() {}
  async relink() {}
  async send() { const e = new Error('no provider'); e.code = 'not_connected'; throw e; }
}

class SendError extends Error {
  constructor(code, message) { super(message || code); this.code = code; }
}

module.exports = { Provider, SendError };

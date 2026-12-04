'use strict';
/* واجهة MILANO Connect Gateway — عربي، بدون JSON خام. كل النصوص القادمة من البيانات تمر بـ esc(). */
const $ = (s) => document.querySelector(s);
const $$ = (s) => Array.from(document.querySelectorAll(s));
const esc = (s) => String(s == null ? '' : s).replace(/[&<>"']/g, (c) => ({ '&': '&amp;', '<': '&lt;', '>': '&gt;', '"': '&quot;', "'": '&#39;' }[c]));

const ST = { scheduled: 'مجدولة', queued: 'منتظرة', held: 'موقوفة', sending: 'تنرسل', sent: 'انرسلت', delivered: 'وصلت', read: 'انقرت', failed: 'فشلت', cancelled: 'ملغية', simulated: 'تجربة', unknown: 'مجهولة' };
const HOLD = {
  no_subscriber_data: 'ماكو بيانات للمشترك من المزامنة — زامن من الآيفون',
  subscriber_changed: 'بيانات المشترك تغيّرت بعد بناء الرسالة — التطبيق يعيد بناءها',
  stale_data: 'بيانات المشترك قديمة — زامن هسه',
  stale_portal_data: 'بيانات البوابة قديمة — حدّث المشترك من البوابة',
  messaging_stopped: 'المشترك موقف المراسلات',
  consent_denied: 'المشترك رافض الرسائل',
  consent_required: 'ماكو موافقة مسجلة لهذا النوع — سجّل الموافقة بالتطبيق',
  phone_mismatch: 'رقم الرسالة مو نفس رقم المشترك الحالي — صلّح الرقم',
  validation_failed: 'انحجزت للمراجعة (تغيّر دور الحاسبة)',
};
const ERR = { expired: 'انتهت صلاحيتها قبل الإرسال', cancelled: 'ألغاها التطبيق', not_on_whatsapp: 'الرقم مو على واتساب', not_connected: 'واتساب مو متصل', uncertain: 'ما نعرف إذا وصلت (ما تنعاد)', interrupted: 'انقطع البرنامج أثناء الإرسال (ما تنعاد)', send_failed: 'فشل الإرسال' };
const EV = {
  expiry3d: 'انتهاء بعد 3 أيام', expiry1d: 'انتهاء باچر', expiryDay: 'انتهاء اليوم', afterExpiry: 'بعد الانتهاء', debtReminder: 'تذكير دين', promiseDue: 'موعد وعد التسديد',
  debtAdded: 'دين جديد', debtPartial: 'تسديد جزئي', debtPaid: 'تسديد كامل', archivedDebtPaid: 'تسديد دين مؤرشف', renewal: 'تجديد', extension: 'تمديد', activation: 'تفعيل',
  serviceSuspended: 'قطع الخدمة', serviceResumed: 'رجوع الخدمة', outage: 'عطل', restored: 'رجوع بعد عطل', broadcast: 'رسالة جماعية', notice: 'تنبيه',
};
const WA = { connected: ['متصل', 'ok'], qr_required: ['يحتاج مسح QR', 'warn'], disconnected: ['مفصول', 'bad'], restricted: ['مقيّد من واتساب', 'bad'] };
const PAUSE = { emergency_stop: 'إيقاف طارئ', switch_primary: 'تبديل السيرفر الرئيسي', backup_role: 'هاي الحاسبة احتياطية', real_sending_disabled: 'الإرسال الحقيقي مو مفعّل بعد', selftest: 'فحص' };

const fmt = (iso) => {
  if (!iso) return '—';
  const d = new Date(iso);
  return d.toLocaleString('ar-IQ', { timeZone: 'Asia/Baghdad', year: 'numeric', month: 'numeric', day: 'numeric', hour: 'numeric', minute: '2-digit' });
};
const ago = (iso) => {
  if (!iso) return 'ما صارت';
  const m = Math.round((Date.now() - Date.parse(iso)) / 60000);
  if (m < 1) return 'هسه'; if (m < 60) return `قبل ${m} دقيقة`;
  const h = Math.round(m / 60); if (h < 48) return `قبل ${h} ساعة`;
  return `قبل ${Math.round(h / 24)} يوم`;
};
const num = (n) => Number(n || 0).toLocaleString('ar-IQ');
const maskPhone = (p) => (p ? `${'•'.repeat(Math.max(0, String(p).length - 4))}${String(p).slice(-4)}` : '—');

let S = null; // آخر حالة
let INFO = null;
let page = 'home';
const msgQ = { status: '', search: '', offset: 0 };
const subQ = { search: '', offset: 0 };

async function call(cmd, args) {
  const r = await window.gw.call(cmd, args);
  if (!r.ok) throw new Error(r.error || 'خطأ');
  return r.result;
}
function toast(t) { const el = $('#toast'); el.textContent = t; el.classList.remove('hidden'); clearTimeout(toast.t); toast.t = setTimeout(() => el.classList.add('hidden'), 3200); }
async function act(fn, ok) { try { const r = await fn(); if (r !== null && ok) toast(ok); await refresh(); return r; } catch (e) { toast(e.message); return null; } }

// ───────── تنقل ─────────
$$('#nav button').forEach((b) => b.addEventListener('click', () => go(b.dataset.page)));
function go(p) {
  page = p;
  $$('#nav button').forEach((b) => b.classList.toggle('on', b.dataset.page === p));
  $$('.page').forEach((s) => s.classList.toggle('hidden', s.id !== `page-${p}`));
  render();
}

// ───────── تحديث ─────────
async function refresh() {
  try {
    [INFO, S] = await Promise.all([call('app.info'), call('app.state')]);
  } catch (e) { /* الخادم يعيد التشغيل */ }
  render();
}

function render() {
  if (INFO) {
    $('#ver').textContent = INFO.version;
    document.documentElement.dataset.theme = INFO.theme;
  }
  renderBanner();
  if (!S) { $('#home-cards').innerHTML = '<div class="card bad"><div class="t">البوابة</div><div class="v">تشتغل…</div><div class="s">الخادم دا يبدي أو يعيد التشغيل</div></div>'; return; }
  const paused = S.settings.paused;
  $('#btn-stop').classList.toggle('hidden', paused);
  $('#btn-resume').classList.toggle('hidden', !paused);
  const waBad = S.whatsapp.state !== 'connected';
  $('#nav-wa').className = `dot ${waBad ? (S.whatsapp.state === 'qr_required' ? 'amber' : 'red') : ''}`;
  $('#nav-link').className = `dot ${!S.net.listening ? 'red' : (S.net.diag.length ? 'amber' : '')}`;
  if (page === 'home') renderHome();
  if (page === 'wa') renderWa();
  if (page === 'msgs') renderMsgs();
  if (page === 'subs') renderSubs();
  if (page === 'link') renderLink();
  if (page === 'set') renderSet();
}

function renderBanner() {
  const b = $('#banner');
  let t = ''; let amber = false;
  if (INFO && INFO.serverFatal) t = INFO.serverFatal;
  else if (S && !S.net.listening) t = `البوابة مو مستلمة اتصالات: ${S.net.bindError === 'EADDRINUSE' ? 'المنفذ 8765 مشغول ببرنامج ثاني (شوف صفحة الربط)' : (S.net.bindError || 'دا تبدي')}`;
  else if (S && S.settings.paused) { t = `الإرسال موقوف (${PAUSE[S.settings.pauseReason] || S.settings.pauseReason || 'إيقاف'}). المزامنة والإلغاء شغّالين.`; amber = true; }
  else if (S && S.settings.role === 'backup') { t = 'هاي الحاسبة «احتياطية»: تراقب فقط وما ترسل.'; amber = true; }
  b.textContent = t;
  b.className = `banner${amber ? ' amber' : ''}${t ? '' : ' hidden'}`;
}

function card(t, v, s, cls, to) { return `<div class="card ${cls}" data-go="${to || ''}"><div class="t">${esc(t)}</div><div class="v">${esc(v)}</div><div class="s">${esc(s)}</div></div>`; }

function renderHome() {
  const st = S.status; const q = st.queue;
  const [waT, waC] = WA[S.whatsapp.state] || [S.whatsapp.state, 'bad'];
  const next = st.nextScheduledAt && new Intl.DateTimeFormat('ar-IQ', {
    timeZone: 'Asia/Baghdad', dateStyle: 'short', timeStyle: 'short',
  }).format(new Date(st.nextScheduledAt));
  const syncResult = st.sync.lastResult;
  const sendT = st.sending.paused ? 'موقوف' : (st.sending.dryRun ? 'تجربة فقط' : 'شغّال');
  const sendS = st.sending.paused ? (PAUSE[st.sending.reason] || st.sending.reason || '') : (S.settings.realSendingEnabled ? 'الإرسال الحقيقي مفعّل' : '');
  const link = S.net.listening ? (S.net.urls[0] ? S.net.urls[0].url.replace(/^https?:\/\//, '') : 'ماكو شبكة') : 'متوقف';
  $('#home-cards').innerHTML = [
    card('واتساب', waT, S.whatsapp.account ? `\u200E+${S.whatsapp.account}` : (S.whatsapp.detail || ''), waC, 'wa'),
    card('الإرسال', sendT, sendS, st.sending.paused ? 'warn' : 'ok', 'set'),
    card('الطابور', num(q.scheduled + q.queued + q.held), `موقوفة ${num(q.held)} · فشلت ${num(q.failed)}`, q.held || q.failed || q.unknown ? 'warn' : 'ok', 'msgs'),
    card('آخر مزامنة', ago(st.sync.lastSyncAt), `${num(st.sync.subscribers)} مشترك`, st.sync.lastSyncAt && Date.now() - Date.parse(st.sync.lastSyncAt) < 6 * 3600000 ? 'ok' : 'warn', 'subs'),
    card('موعد أقرب رسالة', next || '—', 'بتوقيت بغداد', '', 'msgs'),
    card('دور الخادم', st.server.role === 'backup' ? 'احتياطي' : 'أساسي',
      syncResult ? `آخر دفعة · مقبول ${num(syncResult.accepted)} · مرفوض ${num(syncResult.rejected)}` : '', '', 'set'),
    card('الاتصال', link, S.net.diag.length ? `${S.net.diag.length} ملاحظة` : 'جاهز للآيفون', !S.net.listening ? 'bad' : (S.net.diag.length ? 'warn' : 'ok'), 'link'),
  ].join('');
  $$('#home-cards .card').forEach((c) => c.addEventListener('click', () => c.dataset.go && go(c.dataset.go)));
  const issues = [];
  if (S.whatsapp.state !== 'connected') issues.push({ red: S.whatsapp.state !== 'qr_required', text: `واتساب ${WA[S.whatsapp.state] ? WA[S.whatsapp.state][0] : S.whatsapp.state}`, fix: S.whatsapp.detail || 'روح لصفحة واتساب' });
  if (!S.settings.realSendingEnabled) issues.push({ text: 'الإرسال الحقيقي مو مفعّل', fix: 'فعّله من الإعدادات لما تكون جاهز (المحاكاة شغّالة)' });
  for (const d of S.net.diag) issues.push({ red: /port|bind|no_lan/.test(d.code), text: d.text, fix: d.fix });
  if (syncResult?.rejected) issues.push({ text: `رُفض ${num(syncResult.rejected)} من آخر دفعة مزامنة`,
    fix: syncResult.reasons.map((reason) => ({ stale_revision: 'مراجعة أقدم أو مكررة', stale_source: 'بيانات المصدر أقدم' })[reason] || reason).join(' · ') });
  if (q.unknown) issues.push({ text: `${num(q.unknown)} رسالة حالتها مجهولة`, fix: 'تأكد يدوياً من واتساب إذا وصلت؛ البرنامج ما يعيدها' });
  if (!S.tokenSet) issues.push({ red: true, text: 'مفتاح الربط غير مهيأ', fix: 'أعد تشغيل البرنامج' });
  $('#home-issues').innerHTML = issues.length
    ? issues.map((i) => `<div class="issue ${i.red ? 'red' : ''}"><i class="b"></i><div><div>${esc(i.text)}</div><div class="fix">${esc(i.fix || '')}</div></div></div>`).join('')
    : '<div class="issue ok"><i class="b"></i><div>كل شي تمام ✓</div></div>';
  $('#home-queue').innerHTML = Object.keys(ST).map((k) => `<div class="q" data-s="${k}"><b>${num(q[k])}</b><span>${ST[k]}</span></div>`).join('');
  $$('#home-queue .q').forEach((x) => x.addEventListener('click', () => { msgQ.status = x.dataset.s; msgQ.offset = 0; go('msgs'); }));
  const m = INFO && INFO.metrics;
  $('#home-run').innerHTML = `
    <dt>آخر نشاط من الآيفون</dt><dd>${esc(ago(st.lastActivityAt))}</dd>
    <dt>عمر بيانات المصدر</dt><dd>${esc(st.sync.sourceUpdatedAt ? ago(st.sync.sourceUpdatedAt) : '—')}</dd>
    <dt>ساعات الهدوء</dt><dd>${S.settings.quiet.enabled ? `${esc(st.limits.quietHours.start)} – ${esc(st.limits.quietHours.end)} (بغداد)` : 'مطفية'}</dd>
    <dt>الحد</dt><dd>${num(st.limits.perMinute)} بالدقيقة · ${num(st.limits.perHour)} بالساعة</dd>
    <dt>الذاكرة</dt><dd>${m && m.app ? `${num(m.app.memoryMB)} م.ب (الواجهة) ` : ''}${m && m.server ? `· ${num(Math.round(m.server.rss / 1048576))} م.ب (الخادم)` : ''}</dd>
    <dt>إعادة تشغيل الخادم</dt><dd>${INFO ? num(INFO.crashes) : 0} خلال آخر 10 دقايق</dd>`;
}

function renderWa() {
  const w = S.whatsapp;
  const [t, c] = WA[w.state] || [w.state, 'bad'];
  $('#wa-state').textContent = t + (w.account ? ` · \u200E+${w.account}` : '');
  $('#wa-state').className = `big-state ${c}`;
  $('#wa-detail').textContent = [w.detail, w.since ? `من ${fmt(w.since)}` : ''].filter(Boolean).join(' — ');
  const qr = $('#wa-qr');
  if (w.state === 'qr_required' && w.qr) qr.innerHTML = `<img alt="QR" src="${esc(w.qr)}">`;
  else if (w.state === 'connected') qr.innerHTML = '<div class="big-state ok">✓ مربوط</div>';
  else qr.innerHTML = `<div class="muted">${w.state === 'qr_required' ? 'دا يجهز الرمز…' : 'الرمز يطلع هنا لما يحتاج ربط'}</div>`;
  $('#wa-steps').classList.toggle('hidden', w.state === 'connected');
  $('#wa-test').disabled = w.state !== 'connected';
}

async function renderMsgs() {
  const q = S.status.queue;
  $('#msg-chips').innerHTML = [`<span class="chip ${msgQ.status ? '' : 'on'}" data-s="">الكل</span>`]
    .concat(Object.keys(ST).map((k) => `<span class="chip ${msgQ.status === k ? 'on' : ''}" data-s="${k}">${ST[k]}<i>${num(q[k])}</i></span>`)).join('');
  $$('#msg-chips .chip').forEach((c) => c.addEventListener('click', () => { msgQ.status = c.dataset.s; msgQ.offset = 0; renderMsgs(); }));
  let r;
  try { r = await call('messages.list', { ...msgQ, limit: 100 }); } catch (e) { return; }
  $('#msg-total').textContent = `${num(r.total)} رسالة`;
  $('#msg-table tbody').innerHTML = r.items.map((m) => {
    const why = m.status === 'held' ? (HOLD[m.holdReason] || m.holdReason) : (m.error ? (ERR[m.error.code] || m.error.message || m.error.code) : (m.dryRun ? 'تجربة' : ''));
    const acts = [];
    if (['scheduled', 'queued', 'held'].includes(m.status)) acts.push(`<button class="btn small ghost" data-a="cancel" data-id="${esc(m.id)}">إلغاء</button>`);
    if (m.status === 'failed') acts.push(`<button class="btn small" data-a="retry" data-id="${esc(m.id)}">إعادة</button>`);
    return `<tr class="click" data-id="${esc(m.id)}"><td>${esc(fmt(m.updatedAt))}</td><td>${esc(m.subscriberId)}</td><td>${esc(EV[m.eventType] || m.eventType)}</td><td><span class="badge b-${esc(m.status)}">${esc(ST[m.status] || m.status)}</span></td><td>${esc(why)}</td><td>${acts.join(' ')}</td></tr>`;
  }).join('') || '<tr><td colspan="6" class="muted">ماكو رسائل</td></tr>';
  $$('#msg-table tbody tr.click').forEach((tr) => tr.addEventListener('click', (e) => {
    const a = e.target.dataset.a;
    if (a === 'cancel') { e.stopPropagation(); act(() => call('message.cancel', { id: e.target.dataset.id }), 'انلغت'); return; }
    if (a === 'retry') { e.stopPropagation(); act(() => call('message.retry', { id: e.target.dataset.id }), 'رجعت للطابور (تتحقق من جديد)'); return; }
    showMsg(tr.dataset.id);
  }));
  $('#msg-page').textContent = `${num(msgQ.offset + 1)}–${num(Math.min(msgQ.offset + 100, r.total))}`;
  $('#msg-prev').disabled = msgQ.offset === 0;
  $('#msg-next').disabled = msgQ.offset + 100 >= r.total;
}

async function showMsg(id) {
  const m = await call('message.get', { id });
  const why = m.status === 'held' ? (HOLD[m.holdReason] || m.holdReason) : (m.error ? (ERR[m.error.code] || m.error.message) : '');
  $('#drawer-body').innerHTML = `
    <h2>${esc(EV[m.eventType] || m.eventType)} <span class="badge b-${esc(m.status)}">${esc(ST[m.status] || m.status)}</span></h2>
    ${why ? `<div class="note warn">${esc(why)}</div>` : ''}
    <div class="msgtext">${esc(m.text)}</div>
    <dl class="kv">
      <dt>المشترك</dt><dd>${esc(m.subscriberId)}</dd>
      <dt>الهاتف</dt><dd dir="ltr">${esc(m.phone)}</dd>
      <dt>موعد الإرسال</dt><dd>${esc(fmt(m.scheduledAt))}</dd>
      <dt>تنتهي صلاحيتها</dt><dd>${esc(fmt(m.expiresAt))}</dd>
      <dt>انرسلت</dt><dd>${esc(fmt(m.sentAt))}</dd>
      <dt>وصلت</dt><dd>${esc(fmt(m.deliveredAt))}</dd>
      <dt>انقرت</dt><dd>${esc(fmt(m.readAt))}</dd>
      <dt>المحاولة</dt><dd>${num(m.attempt)}</dd>
      <dt>المعرّف</dt><dd dir="ltr">${esc(m.idempotencyKey)}</dd>
    </dl>`;
  $('#drawer').classList.remove('hidden');
}
$('#drawer-x').addEventListener('click', () => $('#drawer').classList.add('hidden'));
$('#drawer').addEventListener('click', (e) => { if (e.target.id === 'drawer') $('#drawer').classList.add('hidden'); });

let msgT = null;
$('#msg-search').addEventListener('input', (e) => { clearTimeout(msgT); msgT = setTimeout(() => { msgQ.search = e.target.value.trim(); msgQ.offset = 0; renderMsgs(); }, 300); });
$('#msg-prev').addEventListener('click', () => { msgQ.offset = Math.max(0, msgQ.offset - 100); renderMsgs(); });
$('#msg-next').addEventListener('click', () => { msgQ.offset += 100; renderMsgs(); });

async function renderSubs() {
  let r;
  try { r = await call('subscribers.list', { search: subQ.search, offset: subQ.offset, limit: 200 }); } catch (e) { return; }
  $('#sub-total').textContent = `${num(r.total)} مشترك`;
  $('#sub-table tbody').innerHTML = r.items.map((s) => {
    const d = s.data || {};
    const c = d.consent || {};
    const cons = c.status === 'granted' ? `موافق (${(c.types || []).length} نوع)` : c.status === 'denied' ? 'رافض' : 'غير مسجلة';
    return `<tr><td>${esc(d.name || '—')}</td><td dir="ltr">${esc(s.id)}</td><td dir="ltr">${esc(maskPhone(d.phone))}</td><td>${esc(d.expiresAt ? fmt(d.expiresAt) : '—')}</td><td>${esc(cons)}</td><td>${d.messagingStopped ? 'موقفة' : 'مسموحة'}</td><td>${esc(ago(s.sourceUpdatedAt))}</td></tr>`;
  }).join('') || '<tr><td colspan="7" class="muted">ماكو مشتركين بعد — اربط تطبيق الآيفون حتى يزامن</td></tr>';
  $('#sub-page').textContent = `${num(subQ.offset + 1)}–${num(Math.min(subQ.offset + 200, r.total))}`;
  $('#sub-prev').disabled = subQ.offset === 0;
  $('#sub-next').disabled = subQ.offset + 200 >= r.total;
}
let subT = null;
$('#sub-search').addEventListener('input', (e) => { clearTimeout(subT); subT = setTimeout(() => { subQ.search = e.target.value.trim(); subQ.offset = 0; renderSubs(); }, 300); });
$('#sub-prev').addEventListener('click', () => { subQ.offset = Math.max(0, subQ.offset - 200); renderSubs(); });
$('#sub-next').addEventListener('click', () => { subQ.offset += 200; renderSubs(); });

function renderLink() {
  const n = S.net;
  $('#link-urls').innerHTML = n.urls.length
    ? n.urls.map((u) => `<div class="url"><code>${esc(u.url)}</code><small>${u.kind === 'tailscale' ? 'Tailscale (من أي مكان)' : `الشبكة المحلية · ${esc(u.name)}`}</small><button class="btn small" data-copy="${esc(u.url)}">نسخ</button></div>`).join('')
    : '<div class="muted">ماكو شبكة محلية. اربط الحاسبة بنفس Wi-Fi الآيفون.</div>';
  $$('#link-urls [data-copy]').forEach((b) => b.addEventListener('click', () => act(() => call('app.copy', { text: b.dataset.copy }), 'انسخ العنوان')));
  const issues = n.diag;
  $('#link-diag').innerHTML = (n.listening ? `<div class="issue ok"><i class="b"></i><div>البوابة مستلمة على المنفذ <span dir="ltr">${esc(n.port)}</span> (كل الشبكات المحلية)</div></div>` : '')
    + (issues.length ? issues.map((d) => {
      const extra = d.code === 'network_public' ? (S.net.win.networks || []).filter((x) => /Public/i.test(x.category)).map((x) => `<button class="btn small ghost" data-private="${esc(x.alias)}">اعتبر «${esc(x.alias)}» خاصة</button>`).join(' ')
        : (d.code === 'port_in_use' || d.code === 'port_other_owner') && n.win && n.win.portOwner ? `<button class="btn small ghost" data-kill="${esc(n.win.portOwner.pid)}" data-name="${esc(n.win.portOwner.name)}">سكّر ${esc(n.win.portOwner.name)}</button>` : '';
      return `<div class="issue ${/port|bind|no_lan/.test(d.code) ? 'red' : ''}"><i class="b"></i><div><div>${esc(d.text)}</div><div class="fix">${esc(d.fix)}</div>${extra}</div></div>`;
    }).join('') : '<div class="issue ok"><i class="b"></i><div>ماكو مشاكل بالشبكة أو جدار الحماية</div></div>')
    + `<div class="muted">آخر فحص: ${esc(n.lastDiagAt ? ago(new Date(n.lastDiagAt).toISOString()) : '—')}</div>`;
  $$('#link-diag [data-private]').forEach((b) => b.addEventListener('click', () => act(() => call('app.net.private', { alias: b.dataset.private }), 'تم')));
  $$('#link-diag [data-kill]').forEach((b) => b.addEventListener('click', () => act(() => call('app.net.killOwner', { pid: b.dataset.kill, name: b.dataset.name }), 'تم')));
  const ts = n.tailscale;
  let h = '';
  if (!ts || !ts.installed) h = '<p class="muted">للوصول من خارج البيت/الشغل بدون فتح منافذ بالراوتر: نصّب <b>Tailscale</b> على الحاسبة والآيفون وسجّل نفس الحساب، ثم اضغط «إعداد الربط البعيد».</p>';
  else if (!ts.running) h = '<p class="muted">Tailscale منصّب لكنه غير متصل. افتحه وسجّل الدخول.</p>';
  else if (!ts.https) h = `<p class="muted">Tailscale شغّال (${esc(ts.dnsName || '')}). الآيفون يرفض عنوان <code dir="ltr">http://100.x.x.x</code> لأسباب أمنية، لذلك نحتاج رابط HTTPS داخل شبكتك الخاصة فقط (Tailscale Serve، بدون Funnel وبدون فتح منافذ للإنترنت).</p>`;
  else h = `<div class="url"><code>${esc(ts.url)}</code><small>HTTPS صالح · داخل Tailscale فقط · استعمله في تطبيق الآيفون</small><button class="btn small" data-copy="${esc(ts.url)}">نسخ</button></div>${ts.funnel ? '<p class="err">تحذير: Funnel مفعّل (إنترنت عام). اضغط «إعداد الربط البعيد» لإيقافه.</p>' : ''}`;
  h += `<div class="row gap"><button class="btn" id="ts-serve">${ts && ts.https ? 'إعادة الإعداد' : 'إعداد الربط البعيد'}</button><button class="btn ghost" id="ts-check">فحص الرابط</button>${ts && ts.https ? '<button class="btn ghost" id="ts-off">إيقاف الربط البعيد</button>' : ''}</div><div id="ts-out" class="log hidden"></div>`;
  $('#link-ts').innerHTML = h;
  const tsOut = (t) => { const o = $('#ts-out'); o.textContent = t; o.classList.remove('hidden'); };
  const showRes = (r) => tsOut(r.ok
    ? `تم. الرابط: ${r.url || ''}\n${r.verified === false ? `تنبيه: تعذّر التحقق من الجهاز نفسه (${r.verifyError}). جرّب من الآيفون.` : (r.verified ? 'تم التحقق: الرابط يرد بشهادة صالحة.' : '')}${r.note ? `\n${r.note}` : ''}`
    : `[${r.code}] ${r.title}\n${r.fix}${r.detail ? `\n\n${r.detail}` : ''}`);
  const sb = $('#ts-serve'); if (sb) sb.addEventListener('click', async () => { tsOut('جاري الإعداد…'); showRes(await call('app.tailscale.serve')); });
  const cb = $('#ts-check'); if (cb) cb.addEventListener('click', async () => {
    tsOut('جاري الفحص…');
    const i = await call('app.tailscale.check');
    tsOut(!i.installed ? `[${i.code}] ${i.title}\n${i.fix}` : !i.running ? `[${i.code || 'not_running'}] ${i.title || 'Tailscale غير متصل'}\n${i.fix || ''}` : `الحالة: ${i.backend}\nالاسم: ${i.dnsName}\nHTTPS Certificates: ${i.httpsCerts === null ? '؟' : i.httpsCerts ? 'مفعّل' : 'غير مفعّل'}\nServe لمنفذ البرنامج: ${i.https ? 'نعم' : 'لا'}\nFunnel: ${i.funnel ? 'مفعّل (غير آمن)' : 'معطّل'}\n${i.https ? `الرابط: ${i.url}\nالرد عبر HTTPS: ${i.verified ? 'ناجح' : `فشل (${i.verifyError})`}` : ''}`);
  });
  const ob = $('#ts-off'); if (ob) ob.addEventListener('click', async () => { showRes(await call('app.tailscale.off')); });  $$('#link-ts [data-copy]').forEach((b) => b.addEventListener('click', () => act(() => call('app.copy', { text: b.dataset.copy }), 'انسخ')));
}

let tokenShown = false;
$('#tok-show').addEventListener('click', async () => {
  tokenShown = !tokenShown;
  $('#link-token').textContent = tokenShown ? await call('app.token.reveal') : '••••••••••••••••••••••••';
  $('#tok-show').textContent = tokenShown ? 'إخفاء' : 'إظهار';
});
$('#tok-copy').addEventListener('click', () => act(() => call('app.token.copy'), 'انسخ المفتاح (ينمسح من الحافظة بعد دقيقتين)'));
$('#tok-rotate').addEventListener('click', async () => {
  const t = await act(() => call('app.token.rotate'), 'تغيّر المفتاح — حدّثه بالآيفون');
  if (t) { tokenShown = true; $('#link-token').textContent = t; $('#tok-show').textContent = 'إخفاء'; }
});
$('#diag-run').addEventListener('click', () => act(() => call('net.diagnose'), 'خلص الفحص'));
$('#net-fix').addEventListener('click', () => act(() => call('app.net.fix'), 'تم الإصلاح'));

let setLoaded = false;
function renderSet() {
  const s = S.settings;
  $('#set-real').checked = !!s.realSendingEnabled;
  $('#set-real-note').textContent = s.realSendingEnabled ? 'مفعّل: الرسائل تنرسل فعلاً بعد التحقق.' : 'متوقف: البوابة تقبل المزامنة والإلغاء والتجربة فقط، والآيفون يحتفظ بالرسائل الحقيقية.';
  $('#set-dry').checked = !!s.dryRunAll;
  $$('#set-role button').forEach((b) => b.classList.toggle('on', b.dataset.v === s.role));
  $$('#set-theme button').forEach((b) => b.classList.toggle('on', INFO && b.dataset.v === INFO.theme));
  $('#set-auto').checked = !!(INFO && INFO.autostart);
  if (!setLoaded) {
    const hm = (m) => `${String(Math.floor(m / 60)).padStart(2, '0')}:${String(m % 60).padStart(2, '0')}`;
    $('#set-quiet-on').checked = !!s.quiet.enabled;
    $('#set-quiet-s').value = hm(s.quiet.startMinutes);
    $('#set-quiet-e').value = hm(s.quiet.endMinutes);
    $('#set-pm').value = s.limits.perMinute;
    $('#set-ph').value = s.limits.perHour;
    $('#set-stale').value = s.maxStalenessMinutes;
    setLoaded = true;
  }
  $('#set-lastbk').textContent = S.lastBackupAt ? `آخر نسخة: ${fmt(S.lastBackupAt)}` : '';
  $('#about').innerHTML = INFO ? `
    <dt>الإصدار</dt><dd>${esc(INFO.version)}</dd>
    <dt>متوافق ويه</dt><dd>تطبيق الآيفون <span dir="ltr">4.1.0+503</span> — عقد MILANO Connect v1</dd>
    <dt>قاعدة البيانات</dt><dd>SQLite (${esc(S.sqlite)})</dd>
    <dt>مجلد البيانات</dt><dd dir="ltr">${esc(INFO.dataDir)}</dd>
    <dt>التوقيع الرقمي</dt><dd>غير موقّع (ويندوز ممكن يطلّع تحذير SmartScreen أول مرة)</dd>
    <dt>المنصة</dt><dd dir="ltr">${esc(INFO.platform)}-${esc(INFO.arch)} · Electron ${esc(INFO.electron)}</dd>` : '';
}
$('#set-real').addEventListener('change', async (e) => { const want = e.target.checked; const r = await act(() => call('app.realSending', { enabled: want }), want ? 'تفعّل الإرسال الحقيقي' : 'توقف الإرسال الحقيقي'); if (r === null) e.target.checked = !want; });
$('#set-dry').addEventListener('change', (e) => act(() => call('dryRun', { enabled: e.target.checked }), e.target.checked ? 'وضع التجربة مفعّل' : 'وضع التجربة مطفي'));
$$('#set-role button').forEach((b) => b.addEventListener('click', () => act(() => call('app.role', { role: b.dataset.v }), 'تغيّر الدور')));
$$('#set-theme button').forEach((b) => b.addEventListener('click', () => act(() => call('app.theme', { theme: b.dataset.v }))));
$('#set-auto').addEventListener('change', (e) => act(() => call('app.autostart', { enabled: e.target.checked }), 'تم'));
$('#set-save').addEventListener('click', () => {
  const m = (v) => { const [h, mi] = v.split(':').map(Number); return h * 60 + mi; };
  act(() => call('settings.set', {
    quiet: { enabled: $('#set-quiet-on').checked, startMinutes: m($('#set-quiet-s').value), endMinutes: m($('#set-quiet-e').value) },
    limits: { perMinute: Number($('#set-pm').value), perHour: Number($('#set-ph').value) },
    maxStalenessMinutes: Number($('#set-stale').value),
  }), 'انحفظت').then(() => { setLoaded = false; render(); });
});
$('#bk-export').addEventListener('click', () => act(() => call('app.backup.export'), 'انحفظت النسخة'));
$('#bk-restore').addEventListener('click', () => act(() => call('app.backup.restore'), 'انسترجعت النسخة'));
$('#log-open').addEventListener('click', () => call('app.openLogs'));
$('#log-show').addEventListener('click', async () => {
  const el = $('#log-list');
  el.classList.toggle('hidden');
  if (el.classList.contains('hidden')) return;
  const l = await call('logs.recent');
  el.innerHTML = l.slice().reverse().map((x) => `<div class="${esc(x.level)}"><span dir="ltr">${esc(fmt(x.t))}</span> — ${esc(x.msg)}</div>`).join('') || '<div>فارغ</div>';
});
$('#wa-diag').addEventListener('click', async () => {
  const el = $('#wa-diag-out');
  const r = await call('wa.diagnostics');
  const d = r.diag;
  const head = d ? `[${d.code}] ${d.title}\n${d.fix}\n${d.at}\n${d.message}${d.browser ? `\nbrowser: ${d.browser} ${d.version || ''} (${d.strategy || '-'})` : ''}` : 'لا يوجد خطأ حالي لواتساب.';
  const att = d && d.attempts ? `\n\n${d.attempts.map((a) => `${a.ok ? 'OK ' : 'FAIL'} ${a.exe} [${a.strategy}] ${a.error || a.version || ''}`).join('\n')}` : '';
  const lg = r.log.map((x) => `${x.t} ${x.level} ${x.msg}`).join('\n');
  el.textContent = `v${r.version}\n${head}${att}\n\n${lg}`;
  el.classList.remove('hidden');
});
$('#wa-probe').addEventListener('click', async () => {
  const el = $('#wa-diag-out');
  el.textContent = 'جاري فحص المتصفح…';
  el.classList.remove('hidden');
  const r = await call('wa.probe');
  el.textContent = (r.chosen ? `OK: ${r.chosen.exe} ${r.chosen.version} [${r.chosen.strategy.name}]\n` : 'FAIL: لم ينجح تشغيل أي متصفح\n') +
    r.attempts.map((a) => `${a.ok ? 'OK ' : 'FAIL'} ${a.exe} [${a.strategy}] ${a.error || a.version || ''}`).join('\n');
});
$('#app-quit').addEventListener('click', () => call('app.quit'));
$('#btn-stop').addEventListener('click', () => act(() => call('pause', { reason: 'emergency_stop' }), 'انوقف الإرسال فوراً'));
$('#btn-resume').addEventListener('click', () => act(() => call('resume'), 'رجع الإرسال'));
$('#wa-restart').addEventListener('click', () => act(() => call('wa.restart'), 'دا يعيد الاتصال'));
$('#wa-relink').addEventListener('click', () => act(() => call('wa.relink'), 'انفصل؛ امسح QR الجديد'));
$('#wa-test').addEventListener('click', async () => {
  const phone = $('#wa-test-phone').value.replace(/\D/g, '');
  const r = await act(() => call('wa.testSend', { phone }), 'انرسلت التجربة');
  $('#wa-test-out').textContent = r ? 'انرسلت — شوف الموبايل.' : '';
});

window.gw.onChanged(() => refresh());
setInterval(refresh, 5000);
refresh();

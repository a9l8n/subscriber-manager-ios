(() => {
  const url = location.href;
  const base = (document.body && document.body.innerText) ||
    (document.documentElement && document.documentElement.innerText) || '';
  const lines = base.split(/\r?\n/).map(line => line.trim()).filter(Boolean);
  const fields = {};
  const expiryDateLabel = /تاريخ\s*(?:الانتهاء|انتهاء|النهاية|نهاية)\s*(?:الصلاحية|الاشتراك)?|تاريخ\s*الصلاحية|expiry|expiration|end[_\s-]*date/i;
  const renewalDateLabel = /تاريخ\s*التجديد|موعد\s*التجديد|renewal/i;
  const visible = element => !!element && element.getClientRects().length > 0;
  const normalize = value => String(value || '')
    .replace(/[٠-٩]/g, digit => String('٠١٢٣٤٥٦٧٨٩'.indexOf(digit)))
    .replace(/[۰-۹]/g, digit => String('۰۱۲۳۴۵۶۷۸۹'.indexOf(digit)))
    .replace(/[٬،]/g, ',').replace(/٫/g, '.');
  const walletLabel = /(?:الرصيد\s*(?:(?:في\s*)?(?:المحفظة|الوكيل|البوابة|الحساب)|المتاح|المتوفر|الحالي|المالي)?|رصيد(?:\s*(?:محفظة|المحفظة|الوكيل|البوابة|بوابة الوكيل|الصفحة|الحساب|الوكلاء))?|المبلغ\s*(?:المتاح|المتوفر)|المحفظة|wallet(?:[-_\s]*(?:balance|amount))?|balance)/i;
  const nonWalletLabel = /رصيد\s*المشترك|الرصيد\s*(?:المتبقي|المستحق|عليه)|رصيد\s*الدين|(?:الدين|المتبقي|المستحق)\s*(?:على\s*)?المشترك/i;
  const numberFrom = value => {
    const normalized = normalize(value).replace(/\u00a0/g, ' ').trim();
    const currency = normalized.match(/([0-9][0-9,.\s]*(?:[٫][0-9]+)?)\s*(?:د\.?\s*ع|ع\.?\s*د|دينار(?:\s*عراقي)?|IQD)|(?:د\.?\s*ع|ع\.?\s*د|دينار(?:\s*عراقي)?|IQD)\s*([0-9][0-9,.\s]*(?:[٫][0-9]+)?)/i);
    if (!currency && /\b\d{1,4}[./-]\d{1,2}[./-]\d{2,4}\b/.test(normalized)) return null;
    const plain = normalized.match(/^([0-9][0-9,.\s]*(?:[٫][0-9]+)?)$/);
    const number = currency ? (currency[1] || currency[2]) : (plain || [])[1];
    if (!number) return null;
    let compact = number.replace(/[\s,]/g, '').replace(/٫/g, '.');
    const dots = (compact.match(/\./g) || []).length;
    if (dots > 1 || (dots === 1 && /\.\d{3}$/.test(compact))) compact = compact.replace(/\./g, '');
    const parsed = Number(compact);
    return Number.isFinite(parsed) && parsed >= 0 ? parsed : null;
  };
  const walletAmountInText = value => {
    const candidates = String(value || '').split(/\r?\n/).map(line => line.trim()).filter(Boolean);
    for (let index = 0; index < candidates.length; index++) {
      if (!walletLabel.test(candidates[index]) || nonWalletLabel.test(candidates[index])) continue;
      const tail = candidates[index].replace(walletLabel, '').replace(/^[\s:：\-–]+/, '');
      const inlineAmount = numberFrom(tail);
      if (inlineAmount !== null) return inlineAmount;
      for (let next = index; next < Math.min(candidates.length, index + 3); next++) {
        if (next > index && (walletLabel.test(candidates[next]) || nonWalletLabel.test(candidates[next]))) break;
        const amount = numberFrom(candidates[next]);
        if (amount !== null) return amount;
      }
    }
    return null;
  };
  const labelValue = labels => {
    for (let index = 0; index < lines.length; index++) {
      const line = lines[index];
      const label = labels.find(item => line.toLocaleLowerCase().includes(item.toLocaleLowerCase()));
      if (!label) continue;
      const at = line.toLocaleLowerCase().indexOf(label.toLocaleLowerCase());
      const tail = line.slice(at + label.length).replace(/^\s*[:：\-–]?\s*/, '').trim();
      if (tail && tail !== ':' && tail !== '：') return tail;
      for (let next = index + 1; next < Math.min(lines.length, index + 4); next++) {
        const candidate = lines[next];
        if (!candidate || labels.some(item => candidate.toLocaleLowerCase().startsWith(item.toLocaleLowerCase()))) break;
        if (!/^(?:عرض|تعديل|حذف|إغلاق|رجوع|استيراد|الاشتراكات|التفاصيل)$/i.test(candidate)) return candidate;
      }
    }
    return '';
  };
  const inputExtra = Array.from(document.querySelectorAll('input,select,textarea'))
    .filter(element => visible(element) && element.type !== 'password' && element.type !== 'hidden')
    .map(element => {
      const refs = (element.getAttribute('aria-labelledby') || '').split(/\s+/)
        .map(id => document.getElementById(id)?.innerText || '').join(' ');
      const box = element.closest('.mat-mdc-form-field,.mat-form-field');
      const nearbyLabels = box ? Array.from(box.querySelectorAll('mat-label,.mat-mdc-form-field-label,.mdc-floating-label'))
        .filter(label => !label.contains(element)).map(label => label.innerText || '').join(' ') : '';
      const label = [...(element.labels || [])].map(item => item.innerText || '').join(' ') + ' ' +
        refs + ' ' + nearbyLabels + ' ' + (element.getAttribute('aria-label') || '') + ' ' +
        (element.placeholder || '') + ' ' + (element.name || '') + ' ' + (element.id || '');
      const raw = label.toLowerCase();
      const value = String(element.value || '').trim();
      if (!value) return '';
      if (/(اسم المشترك|الاسم الثلاثي|customer name|full name|subscriber name)/i.test(raw)) fields.name = value;
      if (/(رقم الهاتف|رقم الموبايل|الهاتف|الموبايل|phone|mobile)/i.test(raw)) fields.phone = value;
      if (/(يوزر الاشتراك|اسم المستخدم|اسم اليوزر|اسم الدخول|username|user name|login|pppoe)/i.test(raw)) fields.subscriptionName = value;
      if (/(اسم الجهاز|device|ont)/i.test(raw)) fields.deviceName = value;
      if (/(بطاقة تعريف|رقم الاشتراك|subscription id)/i.test(raw)) fields.portalSubscriptionId = value;
      if (/(الباقة|الخدمات|الخدمة|الخطة|السرعة|نوع الاشتراك|اسم الاشتراك|package|plan|speed|service)/i.test(raw)) fields.package = value;
      if (/(السعر الشهري|سعر الاشتراك|monthly price|price)/i.test(raw)) fields.price = value;
      if (/(مبلغ العملية|مبلغ الدفعة|المبلغ|amount)/i.test(raw)) fields.amount = value;
      if (/(تاريخ التفعيل|تاريخ البدء|تاريخ البداية|activation|start date)/i.test(raw)) fields.activationDate = value;
      if (expiryDateLabel.test(raw)) fields.expiryDate = value;
      else if (renewalDateLabel.test(raw)) fields.renewalDate = value;
      return label.trim() ? label.trim() + ': ' + value : '';
    }).filter(Boolean).join('\n');

  fields.name = fields.name || labelValue(['اسم المشترك الثلاثي','الاسم الثلاثي','اسم المشترك','اسم العميل','اسم الزبون','customer name','full name']);
  fields.phone = fields.phone || labelValue(['رقم الهاتف','رقم الموبايل','الهاتف','الموبايل','phone','mobile']);
  fields.portalSubscriptionId = fields.portalSubscriptionId || labelValue(['بطاقة تعريف','رقم الاشتراك','subscription id']);
  fields.deviceName = fields.deviceName || labelValue(['اسم الجهاز','device name','ont']);
  fields.subscriptionName = fields.subscriptionName || labelValue(['يوزر الاشتراك','اسم المستخدم','اسم اليوزر','اسم الدخول','username','pppoe']);
  fields.package = fields.package || labelValue(['اسم الباقة','الباقة الحالية','الباقة','الخدمات','الخدمة','الخطة','السرعة','نوع الاشتراك','package','plan','speed','service']);
  fields.price = fields.price || labelValue(['السعر الشهري','سعر الاشتراك','monthly price']);
  fields.amount = fields.amount || labelValue(['مبلغ العملية','مبلغ الدفعة','المبلغ المستلم','المبلغ','amount']);
  fields.activationDate = fields.activationDate || labelValue(['تاريخ التفعيل','تاريخ البدء','تاريخ البداية','activation date']);
  fields.expiryDate = fields.expiryDate || labelValue(['تاريخ انتهاء الصلاحية','تاريخ انتهاء الاشتراك','تاريخ الانتهاء','تاريخ نهاية الصلاحية','تاريخ الصلاحية','expiry date','expiration date','end date']);
  fields.renewalDate = fields.renewalDate || labelValue(['تاريخ التجديد','موعد التجديد','renewal date']);

  if (!fields.name) {
    const headings = Array.from(document.querySelectorAll('h1,h2,h3,[role="heading"]')).filter(visible).map(element => (element.innerText || '').trim());
    fields.name = headings.find(value => /^[\u0600-\u06ff\s]{8,}$/.test(value) && value.trim().split(/\s+/).length >= 3 && !/(الاشتراكات|لوحة التحكم|صفحة وكيل|بوابة الوكيل)/.test(value)) || '';
  }
  if (!fields.name) {
    fields.name = lines.find(value => /^[\u0600-\u06ff\s]{10,}$/.test(value) && value.trim().split(/\s+/).length >= 3 && !/(الاشتراكات|لوحة التحكم|صفحة وكيل|بوابة الوكيل|تاريخ|المنطقة|طريقة الدفع|حالة|التفاصيل)/.test(value)) || '';
  }
  if (!fields.phone) {
    const phones = [...new Set((normalize(base).match(/(?:00964|\+?964|0)7(?:[\s-]?\d){9}/g) || []).map(value => value.replace(/[\s+-]/g, '').replace(/^00964/, '0').replace(/^964/, '0')))];
    if (phones.length === 1) fields.phone = phones[0];
  }
  if (fields.phone) {
    let phone = normalize(fields.phone).replace(/\D/g, '');
    if (phone.startsWith('00964')) phone = '0' + phone.slice(5);
    else if (phone.startsWith('9647') && phone.length === 13) phone = '0' + phone.slice(3);
    else if (phone.startsWith('7') && phone.length === 10) phone = '0' + phone;
    fields.phone = phone;
  }

  const path = location.pathname || '';
  const idMatch = path.match(/\/(?:customer-details|extend-subscription|renew-subscription|customers?|subscribers?|subscriptions?)\/(?:details\/|view\/)?([^/?#]+)/i);
  const customerId = idMatch && !/^(?:list|search|new|create|edit)$/i.test(idMatch[1]) ? idMatch[1] : '';
  const detailMarkers = ['بطاقة تعريف','رقم الاشتراك','مدة الالتزام','فترة الالتزام','تاريخ انتهاء الصلاحية','تاريخ انتهاء الاشتراك','التجديد التلقائي','طريقة الدفع','المنطقة','اسم الجهاز'];
  const markerCount = detailMarkers.filter(marker => base.includes(marker)).length;
  const routeDetails = !!customerId;
  const noticeText = Array.from(document.querySelectorAll('[role="alert"],[role="status"],[aria-live="assertive"],[aria-live="polite"],[class*="toast"],[class*="snack"],[class*="alert"],[class*="notification"],.swal2-popup,.mat-mdc-snack-bar-container'))
    .filter(visible).map(element => element.innerText || '').join('\n');
  const noticeSucceeded = /(?:بنجاح|نجحت\s+العملية|اكتملت\s+العملية|تمت\s+العملية|تم\s+تنفيذ\s+العملية|تم\s+إتمام\s+العملية|operation\s+(?:completed|successful)|request\s+(?:completed|successful))/i.test(noticeText) ||
    /(?:تم|تمت)\s+(?:تفعيل|تمديد|تجديد|إضافة|اضافة|إنشاء|انشاء|تسجيل|التمديد|التجديد|التفعيل)(?:\s+(?:اشتراك|الاشتراك|مشترك|المشترك|الخدمة|العملية))?(?:\s|$|[.!،])/i.test(noticeText);
  const successPhrases = [
    ['extension', ['تم تمديد اشتراك','تمديد اشتراك','تمديد الاشتراك','تم تمديد الاشتراك','تم التمديد','تم بنجاح تمديد','تمديد الاشتراك بنجاح','تمديد الخدمة','تم تمديد الخدمة','subscription extended','extension successful']],
    ['renewal', ['تم تجديد اشتراك','تجديد اشتراك','تجديد الاشتراك','تم تجديد الاشتراك','تم التجديد','تم بنجاح تجديد','تجديد الاشتراك بنجاح','تم تجديد الخدمة','subscription renewed','renewal successful']],
    ['activation', ['تم تفعيل اشتراك','تفعيل اشتراك','تفعيل الاشتراك','تم تفعيل الاشتراك','تم التفعيل','تم إضافة المشترك','تمت إضافة المشترك','تم إنشاء الاشتراك','تفعيل الاشتراك بنجاح','تم تنفيذ التفعيل','subscription activated','activation successful']]
  ];
  let success = noticeSucceeded, operationType = '', operationText = noticeSucceeded ? noticeText : '';
  const successSource = noticeText || (/\/(?:success|receipt|completed|confirmation)(?:\/|$)/i.test(path) ? base.slice(0, 1400) : '');
  const searchable = successSource.toLowerCase();
  if (noticeSucceeded) {
    const context = noticeText + ' ' + path;
    operationType = /تمديد|extend/i.test(context) ? 'extension' : /تجديد|renew/i.test(context) ? 'renewal' : 'activation';
  }
  for (const [kind, phrases] of success ? [] : successPhrases) {
    for (const phrase of phrases) {
      let from = 0, index;
      while ((index = searchable.indexOf(phrase.toLowerCase(), from)) >= 0) {
        const tail = successSource.slice(index, index + 450);
        if (tail.includes('بنجاح') || /successfully|successful/i.test(tail)) {
          success = true; operationType = kind;
          operationText = successSource.slice(Math.max(0, index - 120), Math.min(successSource.length, index + 450));
          break;
        }
        from = index + phrase.length;
      }
      if (success) break;
    }
    if (success) break;
  }
  if (!success && /(?:بنجاح|نجحت\s+العملية|اكتملت\s+العملية|تمت\s+العملية|تم\s+تنفيذ\s+العملية|تم\s+إتمام\s+العملية|operation\s+(?:completed|successful)|request\s+(?:completed|successful)|(?:تم|تمت)\s+(?:تفعيل|تمديد|تجديد|إضافة|اضافة|إنشاء|انشاء|تسجيل|التمديد|التجديد|التفعيل))/i.test(successSource)) {
    success = true;
    const context = successSource + ' ' + path;
    operationType = /تمديد|extend/i.test(context) ? 'extension' : /تجديد|renew/i.test(context) ? 'renewal' : 'activation';
    operationText = successSource.slice(0, 900);
  }
  const hasCustomerFields = !!fields.name && !!fields.phone && !!(fields.subscriptionName || fields.package || fields.portalSubscriptionId);
  const details = routeDetails || (markerCount >= 2 && !!(fields.name || fields.portalSubscriptionId)) || (success && hasCustomerFields);
  const passwordVisible = Array.from(document.querySelectorAll('input[type="password"]')).some(visible);
  const loggedInMarker = /(?:الاشتراكات|الاشتراك|رصيد الوكيل|الرصيد|المحفظة|صفحة وكيل|لوحة التحكم|تسجيل الخروج|logout|dashboard|subscriptions|wallet|balance)/i.test(base);
  const loginPage = /\/(?:auth\/)?login\/?$/i.test(path) || passwordVisible ||
    (/تسجيل الدخول|sign\s*in|login/i.test(base.slice(0, 900)) && !loggedInMarker);
  const authenticated = location.hostname === 'admin.ftth.iq' && !loginPage && loggedInMarker;

  const walletContexts = [base];
  const walletNodes = [];
  try {
    walletNodes.push(...Array.from(document.querySelectorAll('[aria-label],[title],[class*="wallet"],[class*="balance"],[class*="credit"],[data-balance],[data-wallet-balance]'))
      .filter(visible)
      .filter(element => {
        const text = [element.innerText, element.getAttribute('aria-label'), element.getAttribute('title'),
          element.getAttribute('data-balance'), element.getAttribute('data-wallet-balance'), element.className].join(' ');
        return text.length <= 180 && walletLabel.test(text) && !nonWalletLabel.test(text);
      }));
    for (const node of walletNodes) {
      for (const attribute of ['data-balance', 'data-wallet-balance', 'aria-label', 'title']) {
        const value = node.getAttribute(attribute);
        if (value) walletContexts.push(value);
      }
      let element = node;
      for (let depth = 0; element && depth < 5; depth++, element = element.parentElement) {
        const text = element.innerText || element.textContent || '';
        if (text.length <= 500 && walletLabel.test(text)) walletContexts.push(text);
      }
    }
  } catch {}
  let walletBalance = null;
  for (const context of walletContexts) {
    walletBalance = walletAmountInText(context);
    if (walletBalance !== null) break;
  }
  if (walletBalance === null) {
    for (const node of walletNodes) {
      const raw = node.value || node.getAttribute('data-balance') || node.getAttribute('data-wallet-balance');
      if (raw == null) continue;
      walletBalance = numberFrom(raw);
      if (walletBalance !== null) break;
    }
  }
  if (!operationType) operationType = /extend-subscription|extend|extension/i.test(path) ? 'extension' :
    /renew-subscription|renew|renewal/i.test(path) ? 'renewal' : 'activation';
  const text = base + '\n' + inputExtra;
  return JSON.stringify({url, text, walletText: base, walletBalance, fields, customerId, details,
    authenticated, success, operationType, operationText});
})()

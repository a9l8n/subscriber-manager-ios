(() => {
  const url = location.href;
  const base = (document.body && document.body.innerText) ||
    (document.documentElement && document.documentElement.innerText) || '';
  const fields = {};
  const has = (value, labels) => labels.some(label => value.includes(label));
  const extra = Array.from(document.querySelectorAll('input,select,textarea'))
    .filter(element => element.getClientRects().length > 0)
    .map(element => {
      const refs = (element.getAttribute('aria-labelledby') || '').split(/\s+/)
        .map(id => document.getElementById(id)?.innerText || '').join(' ');
      const box = element.closest('.mat-mdc-form-field,.mat-form-field');
      const nearbyLabels = box ? Array.from(box.querySelectorAll('mat-label,.mat-mdc-form-field-label,.mdc-floating-label'))
        .filter(label => !label.contains(element))
        .map(label => label.innerText || '')
        .join(' ') : '';
      const label = [...(element.labels || [])].map(item => item.innerText || '').join(' ') + ' ' +
        refs + ' ' + nearbyLabels + ' ' +
        (element.getAttribute('aria-label') || '') + ' ' + (element.placeholder || '') + ' ' +
        (element.name || '') + ' ' + (element.id || '');
      const raw = label.toLowerCase();
      const value = String(element.value || '').trim();
      if (!value) return '';
      if (has(raw, ['اسم المشترك الثلاثي','الاسم الثلاثي','اسم المشترك','اسم العميل','اسم الزبون','customer name','full name','subscriber name'])) fields.name = value;
      if (has(raw, ['رقم الهاتف','رقم الموبايل','الهاتف','الموبايل','phone','mobile'])) fields.phone = value;
      if (has(raw, ['يوزر الاشتراك','اسم المستخدم','اسم اليوزر','اسم الدخول','username','user name','user_name','login','pppoe'])) fields.subscriptionName = value;
      if (has(raw, ['اسم الجهاز','device','ont','بطاقة تعريف'])) fields.deviceName = value;
      if (has(raw, ['بطاقة تعريف','رقم الاشتراك','subscription id'])) fields.portalSubscriptionId = value;
      if (has(raw, ['الباقة','الخطة','السرعة','نوع الاشتراك','اسم الاشتراك','package','plan','speed'])) fields.package = value;
      if (has(raw, ['السعر الشهري','سعر الاشتراك','monthly price','price'])) fields.price = value;
      if (has(raw, ['مبلغ العملية','مبلغ الدفعة','المبلغ','amount'])) fields.amount = value;
      if (has(raw, ['تاريخ التفعيل','تاريخ البدء','تاريخ البداية','activation','start date','start_date'])) fields.activationDate = value;
      if (has(raw, ['تاريخ الانتهاء','تاريخ التجديد','موعد التجديد','expiration','expiry','renewal','end_date'])) fields.renewalDate = value;
      return label.trim() ? label.trim() + ': ' + value : '';
    }).filter(Boolean).join('\n');
  const normalize = value => String(value || '')
    .replace(/[٠-٩]/g, digit => String('٠١٢٣٤٥٦٧٨٩'.indexOf(digit)))
    .replace(/[۰-۹]/g, digit => String('۰۱۲۳۴۵۶۷۸۹'.indexOf(digit)))
    .replace(/[٬,]/g, '').replace(/٫/g, '.');
  const lines = base.split(/\r?\n/).map(line => line.trim()).filter(Boolean);
  const walletLabel = /(?:رصيد\s*(?:محفظة|المحفظة|الوكيل|البوابة|بوابة الوكيل)|الرصيد\s*(?:(?:في\s*)?(?:المحفظة|الوكيل|البوابة)|المتاح|المتوفر|الحالي)|wallet\s*(?:balance|amount))/i;
  const numberFrom = value => {
    const normalized = normalize(value);
    const currency = normalized.match(/([0-9]+(?:,[0-9]{3})*(?:\.[0-9]+)?)\s*(?:د\.?\s*ع|ع\.?\s*د|IQD)|(?:د\.?\s*ع|ع\.?\s*د|IQD)\s*([0-9]+(?:,[0-9]{3})*(?:\.[0-9]+)?)/i);
    const number = currency ? (currency[1] || currency[2]) : (normalized.match(/[0-9]+(?:,[0-9]{3})*(?:\.[0-9]+)?/) || [])[0];
    if (!number) return null;
    const parsed = Number(number.replace(/,/g, ''));
    return Number.isFinite(parsed) && parsed >= 0 ? parsed : null;
  };
  let walletBalance = null;
  for (let index = 0; index < lines.length; index++) {
    if (!walletLabel.test(lines[index])) continue;
    for (const candidate of [lines[index], lines[index + 1] || '', lines[index - 1] || '']) {
      walletBalance = numberFrom(candidate);
      if (walletBalance !== null) break;
    }
    if (walletBalance !== null) break;
  }
  const actions = [
    ['extension', ['تم تمديد اشتراك','تمديد اشتراك','تمديد الاشتراك','تم تمديد الاشتراك','تم التمديد','تم بنجاح تمديد','تمديد الاشتراك بنجاح','تمديد الخدمة','تم تمديد الخدمة','subscription extended','extension successful']],
    ['renewal', ['تم تجديد اشتراك','تجديد اشتراك','تجديد الاشتراك','تم تجديد الاشتراك','تم التجديد','تم بنجاح تجديد','تجديد الاشتراك بنجاح','تم تجديد الخدمة','subscription renewed','renewal successful']],
    ['activation', ['تم تفعيل اشتراك','تفعيل اشتراك','تفعيل الاشتراك','تم تفعيل الاشتراك','تم التفعيل','تم إضافة المشترك','تمت إضافة المشترك','تم إنشاء الاشتراك','تفعيل الاشتراك بنجاح','تم تنفيذ التفعيل','subscription activated','activation successful']]
  ];
  let success = false;
  let operationType = '';
  let operationText = '';
  const searchable = base.toLowerCase();
  for (const [kind, phrases] of actions) {
    for (const phrase of phrases) {
      let from = 0;
      let index;
      while ((index = searchable.indexOf(phrase.toLowerCase(), from)) >= 0) {
        const tail = base.slice(index, index + 450);
        if (tail.includes('بنجاح') || /successfully|successful/i.test(tail)) {
          success = true;
          operationType = kind;
          operationText = base.slice(Math.max(0, index - 120), Math.min(base.length, index + 450));
          break;
        }
        from = index + phrase.length;
      }
      if (success) break;
    }
    if (success) break;
  }
  if (!success) {
    const notices = Array.from(document.querySelectorAll('[role="alert"],[role="status"],[class*="toast"],[class*="snack"],[class*="alert"],[class*="notification"]'))
      .filter(element => element.getClientRects().length > 0)
      .map(element => element.innerText || '')
      .join('\n');
    const message = notices.toLowerCase();
    if (/(?:بنجاح|نجحت العملية|تمت العملية|تم تنفيذ العملية|operation (?:completed|successful)|request (?:completed|successful))/i.test(message)) {
      success = true;
      const context = message + ' ' + location.pathname;
      operationType = /تمديد|extend/i.test(context) ? 'extension' : /تجديد|renew/i.test(context) ? 'renewal' : 'activation';
      operationText = notices;
    }
  }
  const path = location.pathname || '';
  const details = /\/(?:customer-details|extend-subscription|renew-subscription)\/[^/?#]+/.test(path) ||
    (success && !!fields.name && !!fields.phone && !!(fields.subscriptionName || fields.package || fields.portalSubscriptionId));
  const idMatch = path.match(/\/(?:customer-details|extend-subscription|renew-subscription)\/([^/?#]+)/);
  const customerId = idMatch ? idMatch[1] : '';
  if (!operationType) operationType = /extend-subscription|extend|extension/i.test(path) ? 'extension' :
    /renew-subscription|renew|renewal/i.test(path) ? 'renewal' : 'activation';
  return JSON.stringify({url, text: base + '\n' + extra, walletText: base, walletBalance,
    fields, customerId, details, success, operationType, operationText});
})()

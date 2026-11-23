(() => {
  const roots = ['#app', '#authScreen'].map(selector => document.querySelector(selector)).filter(Boolean);
  if (!roots.length) return;
  const originalFontStyles = new WeakMap();
  const amountSelector = [
    '.dash-v4-kpi > b',
    '.stat-value'
  ].join(',');
  const mediumAmountSelector = [
    '.dash-v4-subscriber-counts b',
    '.dash-v4-latest .dash-v4-receipt > strong',
    '.dash-v4-latest .dash-v4-debt-entry > strong',
    '.transaction-card-amount',
    '.report-mobile-amount'
  ].join(',');

  const isTextSized = element => {
    if (!(element instanceof HTMLElement) || element.closest('svg')) return false;
    if (/^(INPUT|SELECT|TEXTAREA)$/.test(element.tagName)) return true;
    return [...element.childNodes].some(node => node.nodeType === Node.TEXT_NODE && node.nodeValue.trim());
  };

  const restoreOriginalFontSize = element => {
    const original = originalFontStyles.get(element);
    if (!original) return;
    if (original.value) element.style.setProperty('font-size', original.value, original.priority);
    else element.style.removeProperty('font-size');
  };

  const captureAndScale = element => {
    if (!originalFontStyles.has(element)) {
      originalFontStyles.set(element, {
        value: element.style.getPropertyValue('font-size'),
        priority: element.style.getPropertyPriority('font-size')
      });
    }

    const computed = Number.parseFloat(getComputedStyle(element).fontSize);
    if (!Number.isFinite(computed) || computed <= 0) return;

    let base = Math.max(computed, 12);
    if (element.matches(amountSelector)) base = Math.max(base, 25);
    if (element.matches(mediumAmountSelector)) base = Math.max(base, 18);

    element.style.setProperty('--live-font-base', `${Math.round(base * 100) / 100}px`);
    const isIOSNativeControl = document.documentElement.dataset.platform === 'ios'
      && /^(INPUT|SELECT|TEXTAREA)$/.test(element.tagName)
      && !element.matches('[type="checkbox"],[type="radio"],[type="range"]');
    const scaledFont = 'calc(var(--live-font-base, 16px) * var(--font-scale, 1))';
    element.style.setProperty('font-size', isIOSNativeControl ? `max(16px, ${scaledFont})` : scaledFont, 'important');
    element.setAttribute('data-live-font-scale', '');
  };

  const applyToAdded = nodes => {
    const candidates = [];
    for (const node of nodes) {
      if (!(node instanceof Element)) continue;
      if (isTextSized(node)) candidates.push(node);
      node.querySelectorAll?.('*').forEach(element => {
        if (isTextSized(element)) candidates.push(element);
      });
    }

    const fresh = candidates.filter(element => !element.hasAttribute('data-live-font-scale'));
    if (!fresh.length) return;

    const html = document.documentElement;
    const previous = html.style.getPropertyValue('--font-scale');
    html.style.setProperty('--font-scale', '1');
    for (const element of fresh) captureAndScale(element);
    if (previous) html.style.setProperty('--font-scale', previous);
    else html.style.removeProperty('--font-scale');
  };

  applyToAdded(roots);
  const observer = new MutationObserver(records => {
    const added = [];
    for (const record of records) {
      for (const node of record.addedNodes) {
        if (node.nodeType === Node.ELEMENT_NODE) added.push(node);
        else if (node.nodeType === Node.TEXT_NODE && record.target instanceof Element) added.push(record.target);
      }
    }
    if (added.length) applyToAdded(added);
  });
  for (const root of roots) observer.observe(root, { childList: true, subtree: true });

  window.addEventListener('resize', () => {
    const html = document.documentElement;
    const previous = html.style.getPropertyValue('--font-scale');
    html.style.setProperty('--font-scale', '1');
    for (const root of roots) {
      root.querySelectorAll('[data-live-font-scale]').forEach(element => {
        restoreOriginalFontSize(element);
        element.removeAttribute('data-live-font-scale');
        element.style.removeProperty('--live-font-base');
      });
    }
    applyToAdded(roots);
    if (previous) html.style.setProperty('--font-scale', previous);
    else html.style.removeProperty('--font-scale');
  }, { passive: true });
})();

(() => {
  if (window.LocalStore?.platform !== 'ios') return;

  const migrationKey = 'subscriberManagerDisplayScaleMigration';
  if (localStorage.getItem(migrationKey) !== 'ios-2026-11') {
    const ui = Number(localStorage.getItem('subscriberManagerUiScale'));
    const font = Number(localStorage.getItem('subscriberManagerFontScale'));
    if (!ui || ui === 110) localStorage.setItem('subscriberManagerUiScale', '115');
    if (!font || font === 105) localStorage.setItem('subscriberManagerFontScale', '110');
    localStorage.setItem(migrationKey, 'ios-2026-11');
    document.documentElement.style.setProperty('--ui-scale', String(Number(localStorage.getItem('subscriberManagerUiScale')) / 100));
    document.documentElement.style.setProperty('--font-scale', String(Number(localStorage.getItem('subscriberManagerFontScale')) / 100));
  }

  const roots = ['#app', '#authScreen'].map(selector => document.querySelector(selector)).filter(Boolean);
  const isTextSized = element => {
    if (!(element instanceof HTMLElement) || element.closest('svg')) return false;
    if (/^(INPUT|SELECT|TEXTAREA)$/.test(element.tagName)) return true;
    return [...element.childNodes].some(node => node.nodeType === Node.TEXT_NODE && node.nodeValue.trim());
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
    for (const element of fresh) {
      const size = getComputedStyle(element).fontSize;
      if (size && size !== '0px') {
        element.style.setProperty('--live-font-base', size);
        element.setAttribute('data-live-font-scale', '');
      }
    }
    if (previous) html.style.setProperty('--font-scale', previous);
    else html.style.removeProperty('--font-scale');
  };

  applyToAdded(roots);
  const observer = new MutationObserver(records => {
    const added = [];
    for (const record of records) {
      for (const node of record.addedNodes) {
        if (node.nodeType === Node.ELEMENT_NODE) added.push(node);
      }
    }
    if (added.length) applyToAdded(added);
  });
  for (const root of roots) observer.observe(root, {childList: true, subtree: true});

  window.addEventListener('resize', () => {
    const html = document.documentElement;
    const previous = html.style.getPropertyValue('--font-scale');
    html.style.setProperty('--font-scale', '1');
    for (const root of roots) {
      root.querySelectorAll('[data-live-font-scale]').forEach(element => {
        element.removeAttribute('data-live-font-scale');
        element.style.removeProperty('--live-font-base');
      });
    }
    applyToAdded(roots);
    if (previous) html.style.setProperty('--font-scale', previous);
    else html.style.removeProperty('--font-scale');
  }, {passive: true});
})();

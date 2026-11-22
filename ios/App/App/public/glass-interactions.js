(() => {
  const interactiveSelector = [
    '#app button:not(:disabled)', '#app [role="button"]', '#app .nav-item',
    '#app .dash-v4-kpi', '#app .dash-v4-alert', '#app .dash-v4-receipt',
    '#app .transaction-card', '#app .settings-card', '#app .panel',
    '#app .report-card', '#app .activation-ledger-card', '#app .glass-dock'
  ].join(',');
  const entranceSelector = [
    '#pageContent > .dashboard-v4 > section', '#pageContent .dash-v4-kpis > *',
    '#pageContent .settings-card', '#pageContent .transaction-month-summary',
    '#pageContent .transaction-filter-card', '#pageContent .transaction-card',
    '#pageContent .activation-ledger-card', '#pageContent .speed-connection-card',
    '#pageContent .report-card'
  ].join(',');
  const pointerFine = matchMedia('(pointer:fine)').matches;
  const motionReduced = matchMedia('(prefers-reduced-motion: reduce)').matches;
  const androidPerformanceMode = document.documentElement.dataset.platform === 'android';
  const skipEntranceAnimations = motionReduced || androidPerformanceMode;
  let rippleSequence = 0;

  function initElement(element) {
    element.classList.add('glass-interactive');
    if (!androidPerformanceMode && !element.querySelector(':scope > .glass-glint')) {
      const glint = document.createElement('span');
      glint.className = 'glass-glint';
      glint.setAttribute('aria-hidden', 'true');
      element.prepend(glint);
    }
  }

  function scan(root) {
    if (!(root instanceof Element || root instanceof Document)) return;
    if (root instanceof Element && root.matches(interactiveSelector)) initElement(root);
    root.querySelectorAll?.(interactiveSelector).forEach(initElement);
    if (!skipEntranceAnimations) {
      const entering = root instanceof Element && root.matches(entranceSelector) ? [root] : [];
      entering.push(...(root.querySelectorAll?.(entranceSelector) || []));
      entering.forEach((element, index) => {
        element.classList.remove('glass-enter');
        void element.offsetWidth;
        element.style.setProperty('--glass-enter-delay', `${Math.min(index * 42, 210)}ms`);
        element.classList.add('glass-enter');
        element.addEventListener('animationend', () => element.classList.remove('glass-enter'), {once:true});
      });
    }
  }

  document.addEventListener('pointermove', event => {
    if (!pointerFine || event.pointerType === 'touch') return;
    const element = event.target.closest?.('.glass-interactive');
    if (!element) return;
    const bounds = element.getBoundingClientRect();
    element.style.setProperty('--glass-x', `${event.clientX - bounds.left}px`);
    element.style.setProperty('--glass-y', `${event.clientY - bounds.top}px`);
    element.classList.add('glass-pointer-active');
  }, {passive:true});

  document.addEventListener('pointerleave', event => {
    if (event.target instanceof Element) event.target.classList.remove('glass-pointer-active');
  }, true);

  document.addEventListener('pointerdown', event => {
    const element = event.target.closest?.('.glass-interactive');
    if (!element || event.button > 0) return;
    const bounds = element.getBoundingClientRect();
    element.style.setProperty('--glass-x', `${event.clientX - bounds.left}px`);
    element.style.setProperty('--glass-y', `${event.clientY - bounds.top}px`);
    element.classList.add('glass-pressed');
    if (motionReduced || androidPerformanceMode) return;
    const ripple = document.createElement('span');
    ripple.className = 'glass-ripple';
    ripple.setAttribute('aria-hidden', 'true');
    ripple.style.left = `${event.clientX - bounds.left}px`;
    ripple.style.top = `${event.clientY - bounds.top}px`;
    rippleSequence += 1;
    ripple.dataset.rippleId = String(rippleSequence);
    element.append(ripple);
    ripple.addEventListener('animationend', () => ripple.remove(), {once:true});
  }, {passive:true});

  const release = event => {
    const element = event.target instanceof Element ? event.target.closest('.glass-interactive') : null;
    element?.classList.remove('glass-pressed');
  };
  document.addEventListener('pointerup', release, true);
  document.addEventListener('pointercancel', release, true);

  const page = document.getElementById('pageContent');
  if (page) {
    scan(page);
    new MutationObserver(records => records.forEach(record => record.addedNodes.forEach(scan)))
      .observe(page, {childList:true, subtree:true});
  }
  scan(document);
})();

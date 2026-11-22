(() => {
  const store = window.LocalStore;
  const plugin = store?.platform === 'ios' ? store.iCloudBackup : null;
  if (!plugin) return;

  let timer = 0;
  let busy = false;
  let pending = false;

  function report(message, ok = false) {
    window.dispatchEvent(new CustomEvent('icloudbackupstatus', { detail: { message, ok } }));
  }

  async function refreshStatus() {
    const state = await plugin.status();
    if (!state.connected) {
      report('اختَر مجلدًا داخل iCloud Drive لتفعيل النسخ التلقائي');
      return state;
    }
    report('مجلد iCloud Drive: ' + (state.folderName || 'محدد') + ' · النسخ التلقائي يعمل', true);
    return state;
  }

  async function saveNow({ quiet = false } = {}) {
    if (busy) { pending = true; return false; }
    busy = true;
    try {
      const state = await plugin.status();
      if (!state.connected) {
        report('اختَر مجلدًا داخل iCloud Drive لتفعيل النسخ التلقائي');
        return false;
      }
      const backup = await store.request('/backup');
      await plugin.save({ json: JSON.stringify(backup, null, 2) });
      report('تم حفظ آخر نسخة على iCloud Drive · ' + new Date().toLocaleString('ar-IQ'), true);
      return true;
    } catch (error) {
      report(error.message || 'تعذر حفظ النسخة على iCloud Drive');
      if (!quiet) throw error;
      return false;
    } finally {
      busy = false;
      if (pending) { pending = false; scheduleSave(); }
    }
  }

  async function chooseFolder() {
    const result = await plugin.chooseFolder();
    if (result.cancelled) return result;
    await saveNow();
    return result;
  }

  async function chooseFolderForRestore() {
    const result = await plugin.chooseFolder();
    if (!result.cancelled) await refreshStatus();
    return result;
  }

  async function restoreLatest() {
    const result = await plugin.restore();
    let backup;
    try { backup = JSON.parse(result.json || ''); }
    catch { throw new Error('ملف نسخة iCloud غير صالح'); }
    if (backup?.version !== 1 || !Array.isArray(backup.customers) || !Array.isArray(backup.transactions)) {
      throw new Error('ملف نسخة iCloud غير مدعوم');
    }
    return backup;
  }

  async function disconnect() {
    await plugin.disconnect();
    report('توقف النسخ التلقائي إلى iCloud Drive؛ الملف الموجود يبقى محفوظًا', true);
  }

  function scheduleSave() {
    clearTimeout(timer);
    timer = setTimeout(() => saveNow({ quiet: true }).catch(() => {}), 1200);
  }

  window.addEventListener('localdatachange', scheduleSave);
  document.addEventListener('visibilitychange', () => {
    if (document.visibilityState !== 'visible') return;
    refreshStatus().then(state => { if (state.connected) scheduleSave(); }).catch(error => report(error.message));
  });

  document.addEventListener('click', async event => {
    const button = event.target.closest?.('#icloudAuthRestore');
    if (!button) return;
    event.preventDefault();
    button.disabled = true;
    const errorLabel = document.getElementById('authError');
    if (errorLabel) errorLabel.textContent = '';
    try {
      const selected = await chooseFolderForRestore();
      if (selected.cancelled) return;
      const backup = await restoreLatest();
      await store.request('/restore-before-login', { method: 'POST', body: JSON.stringify(backup) });
      window.showAuth?.(true);
      const hint = document.getElementById('authError');
      if (hint) hint.textContent = 'تمت استعادة البيانات من iCloud. أنشئ كلمة مرور محلية لهذا الجهاز.';
    } catch (error) {
      if (errorLabel) errorLabel.textContent = error.message || 'تعذرت استعادة نسخة iCloud';
      else report(error.message || 'تعذرت استعادة نسخة iCloud');
    } finally {
      button.disabled = false;
    }
  });

  window.ICloudBackup = { chooseFolder, chooseFolderForRestore, refreshStatus, saveNow, restoreLatest, disconnect };
  refreshStatus().catch(error => report(error.message || 'تعذر فحص مجلد iCloud Drive'));
})();

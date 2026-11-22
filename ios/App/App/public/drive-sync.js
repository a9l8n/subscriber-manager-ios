(() => {
  const CLIENT_KEY = 'subscriberManagerGoogleClientId';
  const ENABLED_KEY = 'subscriberManagerDriveAutoEnabled';
  const ARMED_KEY = 'subscriberManagerDriveSyncArmed';
  const TOKEN_SCOPE = 'https://www.googleapis.com/auth/drive.file';
  const FOLDER_NAME = 'نسخ إدارة المشتركين';
  const FILE_NAME = 'إدارة-المشتركين-نسخة-تلقائية.json';
  const RENEW_EARLY_MS = 5 * 60 * 1000;
  const MIN_TOKEN_LIFE_MS = 30 * 1000;

  let clientId = localStorage.getItem(CLIENT_KEY) || '';
  let token = '';
  let tokenExpires = 0;
  let folderId = '';
  let fileId = '';
  let syncArmed = false;
  let pendingInitialUpload = false;
  let busy = false;
  let timer = 0;
  let refreshTimer = 0;
  let refreshPromise = null;

  const status = (message, ok = false) => window.dispatchEvent(
    new CustomEvent('drivebackupstatus', { detail: { message, ok } })
  );

  function loadGoogle() {
    if (window.google?.accounts?.oauth2) return Promise.resolve();
    return new Promise((resolve, reject) => {
      let script = document.querySelector('script[data-google-identity]');
      if (!script) {
        script = document.createElement('script');
        script.src = 'https://accounts.google.com/gsi/client';
        script.async = true;
        script.defer = true;
        script.dataset.googleIdentity = '1';
        document.head.appendChild(script);
      }
      script.addEventListener('load', resolve, { once: true });
      script.addEventListener('error', () => reject(new Error('تعذر تحميل تسجيل الدخول من Google')), { once: true });
      setTimeout(() => window.google?.accounts?.oauth2
        ? resolve()
        : reject(new Error('خدمة تسجيل الدخول من Google غير جاهزة')), 12000);
    });
  }

  function planRenewal() {
    clearTimeout(refreshTimer);
    if (!token || !tokenExpires) return;
    const delay = Math.max(5000, tokenExpires - Date.now() - RENEW_EARLY_MS);
    refreshTimer = setTimeout(() => renewSilently().catch(() => {}), delay);
  }

  function acceptToken(response) {
    if (!response?.access_token) throw new Error('لم يرجع Google رمز دخول صالحًا');
    token = response.access_token;
    tokenExpires = Date.now() + Number(response.expires_in || 3600) * 1000;
    planRenewal();
  }

  function armSync() {
    syncArmed = true;
    localStorage.setItem(ARMED_KEY, '1');
  }

  async function requestToken(prompt, clientSecret = '') {
    if (window.desktopApp?.authorizeGoogleDrive) {
      const response = prompt === 'none'
        ? await window.desktopApp.getGoogleDriveToken(clientId)
        : await window.desktopApp.authorizeGoogleDrive(clientId, clientSecret);
      acceptToken(response);
      return response;
    }
    if (window.LocalStore?.platform === 'ios' && window.GoogleDriveAuth?.authorize) {
      const response = prompt === 'none'
        ? await window.GoogleDriveAuth.refresh({ clientId })
        : await window.GoogleDriveAuth.authorize({ clientId });
      acceptToken(response);
      return response;
    }
    if (window.LocalStore?.platform === 'android' && window.GoogleDriveAuth?.authorize) {
      const response = await window.GoogleDriveAuth.authorize();
      acceptToken(response);
      return response;
    }
    await loadGoogle();
    return new Promise((resolve, reject) => {
      let settled = false;
      const finish = (error, response) => {
        if (settled) return;
        settled = true;
        clearTimeout(deadline);
        if (error) reject(error);
        else {
          try {
            acceptToken(response);
            resolve(response);
          } catch (e) { reject(e); }
        }
      };
      status('بانتظار Google؛ كمّل الموافقة وارجع للتطبيق خلال دقيقتين');
      const deadline = setTimeout(() => finish(new Error('انتهت مهلة الاتصال بـ Google بعد دقيقتين')), 120000);
      const client = window.google.accounts.oauth2.initTokenClient({
        client_id: clientId,
        scope: TOKEN_SCOPE,
        include_granted_scopes: true,
        callback: response => response?.error
          ? finish(new Error('لم يكتمل تجديد إذن Google'))
          : finish(null, response),
        error_callback: error => finish(new Error(error?.message || 'تعذر فتح نافذة Google'))
      });
      try { client.requestAccessToken({ prompt }); }
      catch (e) { finish(e); }
    });
  }

  async function renewSilently() {
    if (refreshPromise) return refreshPromise;
    const nativeAndroid = window.LocalStore?.platform === 'android' && window.GoogleDriveAuth?.authorize && !window.desktopApp?.authorizeGoogleDrive;
    if ((!clientId && !nativeAndroid) || !localStorage.getItem(ENABLED_KEY)) throw new Error('اربط Google Drive مجددًا');
    refreshPromise = requestToken('none')
      .then(() => {
        status('تجدد إذن Google Drive تلقائيًا', true);
        return true;
      })
      .catch(error => {
        if (token && tokenExpires > Date.now() + MIN_TOKEN_LIFE_MS) {
          clearTimeout(refreshTimer);
          refreshTimer = setTimeout(() => renewSilently().catch(() => {}), Math.max(5000, tokenExpires - Date.now() - 60000));
          status('تعذر التجديد الصامت الآن؛ سيُعاد المحاولة قبل انتهاء الجلسة');
        } else {
          token = '';
          tokenExpires = 0;
          clearTimeout(refreshTimer);
          status('انتهت جلسة Google. اضغط «ربط Google Drive» لتجديدها');
        }
        throw error;
      })
      .finally(() => { refreshPromise = null; });
    return refreshPromise;
  }

  async function ensureToken() {
    if (token && tokenExpires > Date.now() + MIN_TOKEN_LIFE_MS) return;
    await renewSilently();
    if (!token || tokenExpires <= Date.now()) throw new Error('انتهت جلسة Google؛ اضغط ربط Google Drive');
  }

  async function apiFetch(url, options = {}, retry = true) {
    await ensureToken();
    const response = await fetch(url, {
      ...options,
      headers: { Authorization: `Bearer ${token}`, ...(options.headers || {}) }
    });
    if (response.status === 401 && retry) {
      token = '';
      tokenExpires = 0;
      await renewSilently();
      return apiFetch(url, options, false);
    }
    if (!response.ok) {
      const message = await response.text().catch(() => '');
      throw new Error(message || `فشل طلب Google (${response.status})`);
    }
    return response.status === 204 ? null : response.json();
  }

  const qstr = value => `'${String(value).replaceAll("'", "\\'")}'`;

  async function findFile(name, parent, mime) {
    const params = new URLSearchParams({
      q: `name=${qstr(name)} and '${parent}' in parents and trashed=false${mime ? ` and mimeType=${qstr(mime)}` : ''}`,
      spaces: 'drive', pageSize: '100', fields: 'files(id,name,mimeType,modifiedTime)'
    });
    const result = await apiFetch(`https://www.googleapis.com/drive/v3/files?${params}`);
    return result.files?.[0] || null;
  }

  async function ensureFolder() {
    if (folderId) return folderId;
    const params = new URLSearchParams({
      q: `name=${qstr(FOLDER_NAME)} and mimeType='application/vnd.google-apps.folder' and trashed=false`,
      spaces: 'drive', pageSize: '100', fields: 'files(id,name)'
    });
    const found = (await apiFetch(`https://www.googleapis.com/drive/v3/files?${params}`)).files?.[0];
    if (found) { folderId = found.id; return folderId; }
    const created = await apiFetch('https://www.googleapis.com/drive/v3/files', {
      method: 'POST', headers: { 'Content-Type': 'application/json' },
      body: JSON.stringify({ name: FOLDER_NAME, mimeType: 'application/vnd.google-apps.folder' })
    });
    folderId = created.id;
    return folderId;
  }

  async function findBackup() {
    const parent = await ensureFolder();
    const found = await findFile(FILE_NAME, parent);
    fileId = found?.id || '';
    return found;
  }

  async function uploadBody(json) {
    const parent = await ensureFolder();
    const metadata = { name: FILE_NAME, mimeType: 'application/json', parents: [parent] };
    let url = 'https://www.googleapis.com/upload/drive/v3/files?uploadType=multipart';
    let method = 'POST';
    if (!fileId) {
      const existing = await findFile(FILE_NAME, parent);
      if (existing) fileId = existing.id;
    }
    if (fileId) {
      url = `https://www.googleapis.com/upload/drive/v3/files/${encodeURIComponent(fileId)}?uploadType=multipart`;
      method = 'PATCH';
      delete metadata.parents;
    }
    const boundary = `-------SubscriberManager${crypto.randomUUID().replaceAll('-', '')}`;
    const body = `--${boundary}\r\nContent-Type: application/json; charset=UTF-8\r\n\r\n${JSON.stringify(metadata)}\r\n--${boundary}\r\nContent-Type: application/json; charset=UTF-8\r\n\r\n${json}\r\n--${boundary}--`;
    const result = await apiFetch(url, {
      method, headers: { 'Content-Type': `multipart/related; boundary=${boundary}` }, body
    });
    fileId = result.id;
    armSync();
    return result;
  }

  async function backupJson() {
    const backup = window.LocalStore
      ? await window.LocalStore.request('/backup')
      : await fetch('/api/backup', { credentials: 'same-origin' }).then(response => {
        if (!response.ok) throw new Error('تعذر قراءة بيانات هذا الجهاز');
        return response.json();
      });
    return JSON.stringify(backup, null, 2);
  }

  async function uploadNow() {
    if (busy) return;
    busy = true;
    try {
      await ensureToken();
      await uploadBody(await backupJson());
      status('تم رفع النسخة إلى Google Drive', true);
    } catch (error) {
      status(error.message || 'تعذر رفع النسخة');
      throw error;
    } finally { busy = false; }
  }

  async function connect(value, clientSecret = '') {
    const nativeAndroid = window.LocalStore?.platform === 'android' && window.GoogleDriveAuth?.authorize && !window.desktopApp?.authorizeGoogleDrive;
    const nativeIOS = window.LocalStore?.platform === 'ios' && window.GoogleDriveAuth?.authorize;
    clientId = nativeAndroid ? '' : String(value || clientId).trim();
    if (!clientId && !nativeAndroid) throw new Error(nativeIOS ? 'أدخل OAuth Client ID من نوع iOS لهذا التطبيق' : 'أدخل Google OAuth Client ID أولًا');
    if (clientId) localStorage.setItem(CLIENT_KEY, clientId); else localStorage.removeItem(CLIENT_KEY);
    await requestToken('', clientSecret);
    localStorage.setItem(ENABLED_KEY, '1');
    const remote = await findBackup();
    if (remote) {
      syncArmed = false;
      localStorage.removeItem(ARMED_KEY);
      pendingInitialUpload = false;
      status('وُجدت نسخة على Drive. اختر استعادتها أو استبدالها ببيانات هذا الجهاز');
    } else {
      const local = window.LocalStore
        ? await window.LocalStore.request('/status').catch(() => ({ setup: false }))
        : await fetch('/api/status', { credentials: 'same-origin' }).then(response => response.json()).catch(() => ({ setup: false }));
      const me = window.LocalStore
        ? await window.LocalStore.request('/me').catch(() => null)
        : await fetch('/api/me', { credentials: 'same-origin' }).then(response => response.ok ? response.json() : null).catch(() => null);
      if (local.setup || me?.user) {
        armSync();
        await uploadNow();
      } else {
        syncArmed = false;
        pendingInitialUpload = true;
        status('تم ربط Drive؛ سجّل الدخول لرفع النسخة الأولى');
      }
    }
    return { found: !!remote, file: remote, needsLogin: pendingInitialUpload };
  }

  async function autoResume() {
    const nativeAndroid = window.LocalStore?.platform === 'android' && window.GoogleDriveAuth?.authorize && !window.desktopApp?.authorizeGoogleDrive;
    if ((!clientId && !nativeAndroid) || !localStorage.getItem(ENABLED_KEY) || !localStorage.getItem(ARMED_KEY)) return false;
    if (token && tokenExpires > Date.now() + MIN_TOKEN_LIFE_MS) {
      syncArmed = true;
      return true;
    }
    try {
      await renewSilently();
      syncArmed = true;
      status('تم تجديد جلسة Google واستئناف النسخ التلقائي', true);
      return true;
    } catch { return false; }
  }

  async function restoreLatest() {
    if (!fileId) await findBackup();
    if (!fileId) throw new Error('ماكو نسخة تلقائية للبرنامج على Google Drive');
    const backup = await apiFetch(`https://www.googleapis.com/drive/v3/files/${encodeURIComponent(fileId)}?alt=media`);
    return typeof backup === 'string' ? JSON.parse(backup) : backup;
  }

  async function armAndUpload() { armSync(); await uploadNow(); }

  async function disconnect() {
    token = '';
    tokenExpires = 0;
    syncArmed = false;
    folderId = '';
    fileId = '';
    pendingInitialUpload = false;
    clearTimeout(refreshTimer);
    localStorage.removeItem(ENABLED_KEY);
    localStorage.removeItem(ARMED_KEY);
    await window.desktopApp?.disconnectGoogleDrive?.();
    status('تم فصل Google Drive');
  }

  async function afterLogin() {
    if (pendingInitialUpload && token) {
      pendingInitialUpload = false;
      armSync();
      await uploadNow();
    }
  }

  function schedule() {
    if (!syncArmed || busy) return;
    clearTimeout(timer);
    timer = setTimeout(() => uploadNow().catch(() => {}), 1400);
  }

  window.addEventListener('localdatachange', schedule);
  document.addEventListener('visibilitychange', () => {
    if (document.visibilityState === 'visible' && localStorage.getItem(ENABLED_KEY) && (!token || tokenExpires < Date.now() + RENEW_EARLY_MS)) {
      renewSilently().catch(() => {});
    }
  });

  window.DriveBackup = {
    connect, uploadNow, restoreLatest, armAndUpload, afterLogin, autoResume, disconnect,
    clientId: () => clientId,
    isConnected: () => Boolean(token && Date.now() < tokenExpires - 15000),
    status: message => status(message)
  };
})();

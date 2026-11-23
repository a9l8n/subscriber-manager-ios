const CACHE_NAME = 'subscriber-manager-pwa-v11';
const CORE = ['/', '/index.html', '/style.css', '/fonts.css', '/fonts/ibm-plex-sans-arabic-400.woff2', '/fonts/ibm-plex-sans-arabic-500.woff2', '/fonts/ibm-plex-sans-arabic-600.woff2', '/fonts/ibm-plex-sans-arabic-700.woff2', '/network-tools.css', '/dashboard-layout-v3.css', '/reference-design-v3.css', '/native-mobile-fixes.css', '/glass-emerald.css', '/app.js', '/glass-interactions.js', '/network-tools.js', '/local-api.js', '/drive-sync.js', '/manifest.webmanifest', '/icons/icon-192.png', '/brand-mark.svg'];
self.addEventListener('install', event => {
  event.waitUntil(caches.open(CACHE_NAME).then(cache => cache.addAll(CORE)).then(() => self.skipWaiting()));
});
self.addEventListener('activate', event => {
  event.waitUntil(caches.keys().then(keys => Promise.all(keys.filter(key => key !== CACHE_NAME).map(key => caches.delete(key)))).then(() => self.clients.claim()));
});
self.addEventListener('fetch', event => {
  const request = event.request;
  const url = new URL(request.url);
  if (request.method !== 'GET' || url.origin !== self.location.origin || url.pathname.startsWith('/api')) return;
  event.respondWith(caches.match(request).then(cached => cached || fetch(request).then(response => {
    if (response.ok && (url.pathname === '/' || /\.(html|css|js|webmanifest|png)$/.test(url.pathname))) {
      const copy = response.clone();
      caches.open(CACHE_NAME).then(cache => cache.put(request, copy));
    }
    return response;
  }).catch(() => caches.match('/index.html'))));
});

const APP_VERSION = 'v4.8.6';
const CACHE_NAME = `client-pro-${APP_VERSION}`;
const LIVE_URL = 'https://mohamedkany1-gif.github.io/CLIENT-PRO/';
const ESSENTIAL = [
  './',
  './index.html',
  './manifest.webmanifest',
  './app-extras.js',
  './version.json',
  './icon-192.png',
  './icon-512.png',
  './icon.svg',
  './offline.html',
  'https://cdn.jsdelivr.net/npm/@supabase/supabase-js@2.119.2/dist/umd/supabase.js',
  'https://cdn.jsdelivr.net/npm/xlsx@0.18.5/dist/xlsx.full.min.js'
];

self.addEventListener('install', event => {
  event.waitUntil((async () => {
    const cache = await caches.open(CACHE_NAME);
    // Each entry on its own: one blocked CDN must not abort the whole install.
    await Promise.allSettled(ESSENTIAL.map(u => cache.add(new Request(u, { cache: 'reload' }))));
    // Carry anything already cached by an older version forward, so the old
    // cache can be dropped in activate without losing a usable copy offline.
    try {
      const keys = await caches.keys();
      for (const key of keys) {
        if (key === CACHE_NAME) continue;
        const old = await caches.open(key);
        const reqs = await old.keys();
        for (const req of reqs) {
          const already = await cache.match(req, { ignoreSearch: true });
          if (already) continue;
          const res = await old.match(req, { ignoreSearch: true });
          if (res) await cache.put(req, res);
        }
      }
    } catch (_) {}
  })());
});

self.addEventListener('activate', event => {
  event.waitUntil((async () => {
    const keys = await caches.keys();
    await Promise.all(keys.filter(k => k !== CACHE_NAME).map(k => caches.delete(k)));
    await self.clients.claim();
    // If the page deleted the cache between install and activate, put the shell back.
    try {
      const cache = await caches.open(CACHE_NAME);
      if (!(await cache.match('./index.html', { ignoreSearch: true }))) {
        await Promise.allSettled(['./index.html', './', './app-extras.js', './offline.html']
          .map(u => cache.add(new Request(u, { cache: 'reload' }))));
      }
    } catch (_) {}
  })());
});

self.addEventListener('message', event => {
  if (event.data && event.data.type === 'SKIP_WAITING') {
    self.skipWaiting();
  }
});

function isFreshOnly(url) {
  return url.pathname.endsWith('/version.json') || url.pathname.endsWith('/sw.js');
}

const CROSS_OK = new Set([
  'https://cdn.jsdelivr.net/npm/@supabase/supabase-js@2.119.2/dist/umd/supabase.js',
  'https://cdn.jsdelivr.net/npm/xlsx@0.18.5/dist/xlsx.full.min.js'
]);

self.addEventListener('fetch', event => {
  const req = event.request;
  if (req.method !== 'GET') return;
  const url = new URL(req.url);
  // Only the app itself and the two libraries we ship offline are ours to answer.
  // Everything else (Supabase API, auth health, any other CDN) goes straight to the
  // network, so its errors look normal and no private response is ever stored.
  if (url.origin !== self.location.origin && !CROSS_OK.has(url.origin + url.pathname)) return;

  // Navigation: network first, but always fall back to the cached app so a cold
  // start with no internet opens the app (and its offline screen) instead of a
  // browser error page.
  if (req.mode === 'navigate') {
    event.respondWith((async () => {
      try {
        const res = await fetch(req);
        if (res && res.ok) {
          const copy = res.clone();
          caches.open(CACHE_NAME).then(c => c.put('./index.html', copy)).catch(() => {});
        }
        return res;
      } catch (_) {
        const cached = (await caches.match('./index.html', { ignoreSearch: true })) ||
                       (await caches.match('./', { ignoreSearch: true })) ||
                       (await caches.match('./offline.html', { ignoreSearch: true }));
        if (cached) return cached;
        return new Response('<!doctype html><meta charset="utf-8"><title>CLIENT PRO</title>' +
          '<body style="font-family:system-ui;background:#f5f6f8;display:flex;align-items:center;justify-content:center;height:100vh;margin:0">' +
          '<div style="background:#fff;border-radius:18px;padding:28px;text-align:center;max-width:320px">' +
          '<p style="color:#a92835;font-weight:700;font-size:18px;margin:0 0 8px">لا يوجد اتصال بالإنترنت</p>' +
          '<p style="color:#334155;margin:0">افتح النت مرة واحدة عشان التطبيق يحمّل نسخته.</p></div></body>',
          { headers: { 'content-type': 'text/html; charset=utf-8' } });
      }
    })());
    return;
  }

  // version.json and sw.js must always be live, otherwise the update check lies.
  if (isFreshOnly(url)) {
    event.respondWith(fetch(req).catch(async () => (await caches.match(req, { ignoreSearch: true })) || Response.error()));
    return;
  }

  // Everything else: serve from cache immediately, refresh in the background.
  event.respondWith((async () => {
    const cached = await caches.match(req, { ignoreSearch: true });
    if (cached) {
      fetch(req).then(res => {
        if (res && res.ok) caches.open(CACHE_NAME).then(c => c.put(req, res.clone())).catch(() => {});
      }).catch(() => {});
      return cached;
    }
    try {
      const res = await fetch(req);
      if (res && res.ok) {
        const copy = res.clone();
        caches.open(CACHE_NAME).then(c => c.put(req, copy)).catch(() => {});
      }
      return res;
    } catch (_) {
      return Response.error();
    }
  })());
});

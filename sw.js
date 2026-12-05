// Navix service worker
// - App shell: network-first, so updates arrive at once and the app still opens offline.
// - Map library (unpkg): served from cache, refreshed in the background.
// - Map tiles are cached by the page itself (cache "nx-map-v1"), never deleted here.
const SHELL = 'navix-shell-v2', LIB = 'nx-lib', KEEP = [SHELL, LIB, 'nx-map-v1'];
const FILES = ['./', './index.html', './manifest.webmanifest', './icon-192.png', './icon-512.png'];

self.addEventListener('install', e => {
  e.waitUntil(caches.open(SHELL).then(c => c.addAll(FILES)).catch(() => {}));
  self.skipWaiting();
});

self.addEventListener('activate', e => {
  e.waitUntil(caches.keys()
    .then(k => Promise.all(k.filter(x => !KEEP.includes(x)).map(x => caches.delete(x))))
    .then(() => self.clients.claim()));
});

self.addEventListener('fetch', e => {
  const req = e.request;
  if (req.method !== 'GET') return;
  const u = new URL(req.url);

  if (u.hostname === 'unpkg.com') {
    e.respondWith(caches.open(LIB).then(async c => {
      const hit = await c.match(req.url);
      const net = fetch(req.url).then(async r => {
        if (r.ok) {
          const body = await r.clone().arrayBuffer();
          c.put(req.url, new Response(body, { headers: { 'content-type': r.headers.get('content-type') || 'application/javascript' } }));
        }
        return r;
      });
      if (hit) { net.catch(() => {}); return hit; }
      return net;
    }));
    return;
  }

  if (u.origin !== location.origin) return;

  e.respondWith(
    fetch(req, { cache: 'no-cache' })
      .then(r => { if (r.ok) { const cp = r.clone(); caches.open(SHELL).then(c => c.put(req, cp)); } return r; })
      .catch(() => caches.match(req, { ignoreSearch: true }).then(r => r || caches.match('./index.html')))
  );
});

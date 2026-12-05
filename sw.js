// Navix service worker
// - App shell: try the network for up to 3.5 s, otherwise open the saved copy at once
//   (a slow or stuck connection must never leave the app on a blank screen).
// - Map library (unpkg): served from cache, refreshed in the background.
// - Map tiles are cached by the page itself (cache "nx-map-v1"), never deleted here.
const SHELL = 'navix-shell-v5', LIB = 'nx-lib', KEEP = [SHELL, LIB, 'nx-map-v1'];
const FILES = ['./', './index.html', './manifest.webmanifest', './icon-192.png', './icon-512.png'];

self.addEventListener('install', e => {
  e.waitUntil(caches.open(SHELL).then(c => c.addAll(FILES)).catch(() => {}));
  self.skipWaiting();
});

self.addEventListener('activate', e => {
  e.waitUntil(caches.keys()
    .then(async k => {
      // keep an older app copy only until the new one is saved
      const fresh = await (await caches.open(SHELL)).match('./index.html');
      return Promise.all(k.filter(x => !KEEP.includes(x) && (fresh || !x.startsWith('navix-shell-'))).map(x => caches.delete(x)));
    })
    .then(() => self.clients.claim()));
});

const timeout = (ms) => new Promise(r => setTimeout(() => r(null), ms));

async function shell(req) {
  const cache = await caches.open(SHELL);
  const net = fetch(req, { cache: 'no-cache' }).then(r => {
    if (r && r.ok) cache.put(req, r.clone());
    return r;
  }).catch(() => null);
  const cached = await (async () => {
    for (const name of await caches.keys()) {
      if (!name.startsWith('navix-shell-')) continue;
      const hit = await (await caches.open(name)).match(req, { ignoreSearch: true });
      if (hit) return hit;
    }
    return null;
  })();
  if (!cached) {
    const r = await net;
    return r || (await caches.match('./index.html')) || new Response('Offline', { status: 503 });
  }
  const fast = await Promise.race([net, timeout(3500)]);
  return fast || cached;
}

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
  if (u.searchParams.has('nxu') || u.pathname.endsWith('version.json')) {
    // explicit update: always wait for the network, then refresh the saved copy
    e.respondWith(fetch(req, { cache: 'reload' }).then(r => {
      if (r.ok && !u.pathname.endsWith('version.json')) {
        const cp = r.clone();
        caches.open(SHELL).then(c => Promise.all([c.put('./index.html', cp.clone()), c.put('./', cp)]));
      }
      return r;
    }).catch(() => shell(req)));
    return;
  }
  e.respondWith(shell(req));
});

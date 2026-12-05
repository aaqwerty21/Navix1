# Real-MapLibre check for Navix offline maps: online load, download an area, then reload offline.
import asyncio, subprocess, time, sys
from playwright.async_api import async_playwright

PAGE = sys.argv[1] if len(sys.argv) > 1 else 'index.html'
BAGHDAD = {'latitude': 35.1778, 'longitude': 45.9861}  # Halabja: small governorate for a quick full download

STATE = """(()=>{const m=REAL.home;return {ok:REAL.ok,nxc:!!REAL.nxc,nxcBad:!!REAL.nxcBad,
  loaded:!!(m&&m._nxOk),feats:m&&m.queryRenderedFeatures?m.queryRenderedFeatures().length:-1,
  style:m&&m.getStyle&&m.getStyle()?Object.values(m.getStyle().sources).map(s=>s.url||(s.tiles||[])[0]):null}})()"""

async def wait_map(pg, label, secs=40):
    for _ in range(secs * 2):
        await pg.wait_for_timeout(500)
        st = await pg.evaluate(STATE)
        if st['loaded'] and st['feats'] > 0:
            break
    await pg.wait_for_timeout(2500)
    st = await pg.evaluate(STATE)
    print(label, st, flush=True)
    return st

async def main():
    srv = subprocess.Popen(['python3', '-m', 'http.server', '8080', '--bind', '127.0.0.1'])
    time.sleep(1)
    ok = True
    try:
        async with async_playwright() as p:
            b = await p.chromium.launch(args=['--use-gl=angle', '--use-angle=swiftshader', '--enable-unsafe-swiftshader', '--ignore-gpu-blocklist'])
            ctx = await b.new_context(viewport={'width': 390, 'height': 844}, permissions=['geolocation'], geolocation=BAGHDAD)
            pg = await ctx.new_page()
            errs = []
            pg.on('pageerror', lambda e: errs.append('PAGEERR ' + str(e)))
            pg.on('console', lambda m: errs.append(m.type + ' ' + m.text) if m.type in ('error', 'warning') else None)
            await pg.goto(f'http://localhost:8080/{PAGE}')
            await pg.evaluate("localStorage.setItem('navix.cfg',JSON.stringify({perm:true,locAllowed:true}))")
            await pg.reload()
            st = await wait_map(pg, 'ONLINE', 45)
            ok &= st['loaded'] and st['feats'] > 0 and st['nxc'] and not st['nxcBad']
            await pg.screenshot(path='shot-online.png')

            await pg.evaluate("openSP('offline')")
            await pg.wait_for_timeout(500)
            await pg.evaluate("void offDownloadGov('halabja')")
            for i in range(240):
                await pg.wait_for_timeout(1000)
                if await pg.evaluate('!NXC.dl'):
                    break
            gov = await pg.evaluate("(()=>{const g=offGovs().halabja;return g?{n:g.n,mb:g.mb,poly:!!g.R,pts:g.R?g.R.reduce((a,r)=>a+r.length,0):0,bb:g.bb}:null})()")
            print('GOV', gov, flush=True)
            areas = [gov] if gov else []
            keys = await pg.evaluate("(async()=>{const c=await caches.open('nx-map-v1');return (await c.keys()).length})()")
            lib = await pg.evaluate("(async()=>{const c=await caches.open('nx-lib');return (await c.keys()).map(r=>r.url)})()")
            print('DOWNLOAD areas', areas, 'cached', keys, 'lib', lib, flush=True)
            ok &= len(areas) == 1
            await pg.screenshot(path='shot-download.png')

            for i in range(30):
                c = await pg.evaluate("!!navigator.serviceWorker.controller")
                if c: break
                await pg.wait_for_timeout(500)
            print('SW', c, await pg.evaluate("navigator.serviceWorker.getRegistrations().then(r=>r.map(x=>[x.scope,!!x.active,!!x.installing,!!x.waiting]))"), flush=True)
            if not c:
                await pg.reload(); await pg.wait_for_timeout(4000)
                print('SW after reload', await pg.evaluate("!!navigator.serviceWorker.controller"), flush=True)
            await ctx.set_offline(True)
            await pg.reload()
            st = await wait_map(pg, 'OFFLINE', 45)
            print('DIAG', await pg.evaluate("[location.href,(performance.getEntriesByType('navigation')[0]||{}).transferSize,!!navigator.serviceWorker.controller,!!window.caches,typeof maplibregl.addProtocol,navigator.onLine]"), flush=True)
            ok &= st['ok'] and st['loaded'] and st['feats'] > 0
            await pg.screenshot(path='shot-offline.png')
            print('ERRORS', errs[:25], flush=True)
            await b.close()
    finally:
        srv.terminate()
    print('RESULT', 'PASS' if ok else 'FAIL')
    sys.exit(0 if ok else 1)

asyncio.run(main())

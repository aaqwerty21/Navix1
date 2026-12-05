# Opens the live Navix site like a phone would, several times, and reports what happens.
import asyncio, sys, time
from playwright.async_api import async_playwright

URL = sys.argv[1] if len(sys.argv) > 1 else 'https://aaqwerty21.github.io/Navix1/'

STATE = """(()=>{const s=document.getElementById('splash');const m=window.REAL&&REAL.home;
return {ready:!!window.__nxReady,splash:s?getComputedStyle(s).display+'/'+s.className:'none',
perm:!!(document.getElementById('perm')||{}).classList?.contains('on'),
mapOk:!!(window.REAL&&REAL.ok),mapLoaded:!!(m&&m._nxOk),feats:m&&m.queryRenderedFeatures?m.queryRenderedFeatures().length:-1,
fs:document.documentElement.classList.contains('fs'),sw:!!navigator.serviceWorker.controller,errs:window.__nxErr||[],
bodyText:document.body.innerText.slice(0,80)}})()"""

async def main():
    async with async_playwright() as p:
        b = await p.chromium.launch(args=['--use-gl=angle', '--use-angle=swiftshader', '--enable-unsafe-swiftshader'])
        dev = p.devices['Pixel 7']
        ctx = await b.new_context(**dev, permissions=['geolocation'], geolocation={'latitude': 33.3152, 'longitude': 44.3661}, locale='ar-IQ')
        pg = await ctx.new_page()
        logs = []
        pg.on('pageerror', lambda e: logs.append('PAGEERR ' + str(e)))
        pg.on('console', lambda m: logs.append(m.type + ' ' + m.text[:200]) if m.type in ('error', 'warning') else None)
        pg.on('requestfailed', lambda r: logs.append('REQFAIL ' + r.url[:120] + ' ' + (r.failure or '')))
        for i, label in enumerate(['first open', 'second open', 'third open', 'after perm']):
            t0 = time.time()
            try:
                if i == 0:
                    await pg.goto(URL, wait_until='domcontentloaded', timeout=60000)
                else:
                    await pg.reload(wait_until='domcontentloaded', timeout=60000)
            except Exception as e:
                print(label, 'NAV FAIL', e)
                continue
            dt = time.time() - t0
            await pg.wait_for_timeout(9000)
            st = await pg.evaluate(STATE)
            print(f'{label}: dom {dt:.1f}s', st, flush=True)
            await pg.screenshot(path=f'live-{i}.png')
            if i == 2:
                try:
                    await pg.click('#perm .btn-p', timeout=3000)
                except Exception as e:
                    print('no perm button', str(e)[:80])
        print('LOGS', logs[:40])
        await b.close()

asyncio.run(main())

# Full-screen explore map on a real map: drag, two-finger rotate, compass reset, perf while moving.
import asyncio, sys, math
from playwright.async_api import async_playwright
sys.path.insert(0, 'tests')
from ov_touch import touch_drag, two_finger_rotate
URL = sys.argv[1]
async def main():
    async with async_playwright() as p:
        b = await p.chromium.launch(args=['--use-gl=angle','--use-angle=swiftshader','--enable-unsafe-swiftshader'])
        ctx = await b.new_context(**p.devices['Pixel 7'], permissions=['geolocation'], geolocation={'latitude':33.3152,'longitude':44.3661})
        pg = await ctx.new_page(); logs=[]
        pg.on('pageerror', lambda e: logs.append('PAGEERR '+str(e)))
        await pg.goto(URL); await pg.evaluate("localStorage.setItem('navix.cfg',JSON.stringify({perm:true,locAllowed:true}))")
        await pg.reload(); await pg.wait_for_timeout(9000)
        await pg.click('#homeExp'); await pg.wait_for_timeout(1500)
        st = "({c:REAL.home.getCenter().toArray().map(v=>+v.toFixed(5)),b:+REAL.home.getBearing().toFixed(1),h:Math.round(document.getElementById('homeInner').getBoundingClientRect().height)})"
        print('OPEN', await pg.evaluate(st), flush=True)
        cdp = await ctx.new_cdp_session(pg)
        await touch_drag(cdp, 200, 500, 120, 350); await pg.wait_for_timeout(1200); print('DRAG', await pg.evaluate(st), flush=True)
        await two_finger_rotate(cdp, 200, 420, deg=60); await pg.wait_for_timeout(1200); print('ROTATE', await pg.evaluate(st), flush=True)
        await pg.click('#explore .nxcompass'); await pg.wait_for_timeout(1200); print('NORTH', await pg.evaluate(st), flush=True)
        await pg.evaluate("history.back()"); await pg.wait_for_timeout(1200)
        print('CLOSED', await pg.evaluate("({parent:document.getElementById('homeInner').parentElement.className,h:Math.round(document.getElementById('homeInner').getBoundingClientRect().height)})"))
        print('LOGS', logs[:8]); await b.close()
asyncio.run(main())

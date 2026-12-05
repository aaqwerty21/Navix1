# Positions of the overlays on the home map with real MapLibre (to catch overlaps).
import asyncio, sys
from playwright.async_api import async_playwright
URL = sys.argv[1]
JS = """(()=>{const box=document.querySelector('.mapcard').getBoundingClientRect();const r=e=>{if(!e)return null;const b=e.getBoundingClientRect();
if(!b.width)return 'hidden';return [Math.round(b.left-box.left),Math.round(b.top-box.top),Math.round(b.width),Math.round(b.height)]};
const tags=[...document.querySelectorAll('.mapcard .mtag')].map(r);
return {card:[Math.round(box.width),Math.round(box.height)],help:r(document.getElementById('helpBtn')),toggle:r(document.querySelector('.mapcard .viewtoggle')),
predict:tags[0],traffic:tags[1],attrib:r(document.querySelector('#homeInner .maplibregl-ctrl-attrib')),
ctrlParents:[...document.querySelectorAll('#homeInner .maplibregl-ctrl')].map(c=>c.parentElement.className)}})()"""
async def main():
    async with async_playwright() as p:
        b = await p.chromium.launch(args=['--use-gl=angle','--use-angle=swiftshader','--enable-unsafe-swiftshader'])
        for name, vp in [('phone', p.devices['Pixel 7']), ('tablet', {'viewport': {'width': 800, 'height': 1280}, 'is_mobile': True, 'has_touch': True})]:
            ctx = await b.new_context(**vp, permissions=['geolocation'], geolocation={'latitude':33.3152,'longitude':44.3661})
            pg = await ctx.new_page()
            await pg.goto(URL); await pg.evaluate("localStorage.setItem('navix.cfg',JSON.stringify({perm:true,locAllowed:true,style:'satellite'}))")
            await pg.reload(); await pg.wait_for_timeout(12000)
            print(name.upper(), await pg.evaluate(JS), flush=True)
            await ctx.close()
        await b.close()
asyncio.run(main())

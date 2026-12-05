# Route overview on a real map: does a finger drag move it, and does two-finger rotate work?
import asyncio, sys
from playwright.async_api import async_playwright
URL = sys.argv[1]
async def touch_drag(cdp, x0, y0, x1, y1, steps=12):
    await cdp.send('Input.dispatchTouchEvent', {'type':'touchStart','touchPoints':[{'x':x0,'y':y0}]})
    for i in range(1, steps+1):
        await cdp.send('Input.dispatchTouchEvent', {'type':'touchMove','touchPoints':[{'x':x0+(x1-x0)*i/steps,'y':y0+(y1-y0)*i/steps}]})
        await asyncio.sleep(0.03)
    await cdp.send('Input.dispatchTouchEvent', {'type':'touchEnd','touchPoints':[]})
async def two_finger_rotate(cdp, cx, cy, r=60, deg=50, steps=12):
    import math
    def pts(a): return [{'x':cx+r*math.cos(a),'y':cy+r*math.sin(a),'id':0},{'x':cx-r*math.cos(a),'y':cy-r*math.sin(a),'id':1}]
    await cdp.send('Input.dispatchTouchEvent', {'type':'touchStart','touchPoints':pts(0)})
    for i in range(1, steps+1):
        await cdp.send('Input.dispatchTouchEvent', {'type':'touchMove','touchPoints':pts(math.radians(deg)*i/steps)}); await asyncio.sleep(0.03)
    await cdp.send('Input.dispatchTouchEvent', {'type':'touchEnd','touchPoints':[]})
async def main():
    async with async_playwright() as p:
        b = await p.chromium.launch(args=['--use-gl=angle','--use-angle=swiftshader','--enable-unsafe-swiftshader'])
        ctx = await b.new_context(**p.devices['Pixel 7'], permissions=['geolocation'], geolocation={'latitude':33.3152,'longitude':44.3661})
        pg = await ctx.new_page(); logs=[]
        pg.on('pageerror', lambda e: logs.append('PAGEERR '+str(e)))
        await pg.goto(URL); await pg.evaluate("localStorage.setItem('navix.cfg',JSON.stringify({perm:true,locAllowed:true}))")
        await pg.reload(); await pg.wait_for_timeout(9000)
        await pg.click('#goBtn'); await pg.wait_for_timeout(500); await pg.fill('#dest','مول بغداد'); await pg.wait_for_timeout(4000)
        await pg.click('#results .res >> nth=0'); await pg.wait_for_timeout(9000)
        info = await pg.evaluate("""(()=>{const o=document.getElementById('overview').getBoundingClientRect();const e=document.elementFromPoint(o.width/2,o.top+o.height*0.45);
          return {ovOn:document.getElementById('overview').classList.contains('on'),ovH:Math.round(o.height),hit:e?e.tagName+'.'+(typeof e.className==='string'?e.className:''):null,
          center:REAL.ov&&REAL.ov.getCenter().toArray().map(v=>+v.toFixed(5)),bearing:REAL.ov&&REAL.ov.getBearing()}})()""")
        print('BEFORE', info, flush=True)
        cdp = await ctx.new_cdp_session(pg)
        h = info['ovH']
        await touch_drag(cdp, 200, h*0.45, 120, h*0.30); await pg.wait_for_timeout(1500)
        print('AFTER DRAG', await pg.evaluate("({center:REAL.ov.getCenter().toArray().map(v=>+v.toFixed(5))})"), flush=True)
        await two_finger_rotate(cdp, 200, h*0.45); await pg.wait_for_timeout(1500)
        print('AFTER ROTATE', await pg.evaluate("({bearing:+REAL.ov.getBearing().toFixed(1),pitch:+REAL.ov.getPitch().toFixed(1)})"), flush=True)
        await pg.click('#ovExp'); await pg.wait_for_timeout(1500)
        print('EXPANDED', await pg.evaluate("({h:Math.round(document.getElementById('overview').getBoundingClientRect().height),screen:innerHeight,compass:!!document.querySelector('#ovMap .maplibregl-ctrl-compass')})"), flush=True)
        await touch_drag(cdp, 200, 600, 260, 400); await pg.wait_for_timeout(1200)
        print('DRAG IN FULL', await pg.evaluate("({center:REAL.ov.getCenter().toArray().map(v=>+v.toFixed(5))})"), flush=True)
        print('LOGS', logs[:8]); await b.close()
if __name__=="__main__": asyncio.run(main())

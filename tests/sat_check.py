# Satellite hybrid check on real MapLibre: imagery tiles load, roads and Arabic labels on top, switch back to dark.
import asyncio, sys
from playwright.async_api import async_playwright
URL = sys.argv[1]
PROBE = """(()=>{const m=REAL.home;if(!m||!m.getStyle())return null;const st=m.getStyle();
const sat=m.getSource('nx-sat');const vis=id=>{try{return m.getLayoutProperty(id,'visibility')||'visible'}catch(e){return '?'}};
return {key:m._nxKey,hasSat:!!sat,satLoaded:sat?m.isSourceLoaded('nx-sat'):false,firstLayers:st.layers.slice(0,3).map(l=>l.id+':'+vis(l.id)),
fillsVisible:st.layers.filter(l=>l.type==='fill'&&vis(l.id)!=='none').length,labels:m.queryRenderedFeatures().filter(f=>f.layer.type==='symbol').slice(0,5).map(f=>f.properties['name:ar']||f.properties.name),
roads:m.queryRenderedFeatures().filter(f=>f.layer.type==='line').length}})()"""
async def main():
    async with async_playwright() as p:
        b = await p.chromium.launch(args=['--use-gl=angle','--use-angle=swiftshader','--enable-unsafe-swiftshader'])
        ctx = await b.new_context(**p.devices['Pixel 7'], permissions=['geolocation'], geolocation={'latitude':33.3152,'longitude':44.3661})
        pg = await ctx.new_page(); logs=[]
        pg.on('console', lambda m: logs.append(m.type+' '+m.text[:160]) if m.type in ('error','warning') else None)
        pg.on('pageerror', lambda e: logs.append('PAGEERR '+str(e)))
        await pg.goto(URL); await pg.evaluate("localStorage.setItem('navix.cfg',JSON.stringify({perm:true,locAllowed:true,style:'satellite'}))")
        await pg.reload(); await pg.wait_for_timeout(15000)
        print('SAT', await pg.evaluate(PROBE), flush=True)
        await pg.screenshot(path='sat.png')
        await pg.evaluate("setCfg?setCfg('style','standard'):(cfg.style='standard',applyAll())"); await pg.wait_for_timeout(8000)
        print('BACK', await pg.evaluate(PROBE), flush=True)
        await pg.evaluate("cfg.style='satellite';applyAll()"); await pg.wait_for_timeout(8000)
        print('SAT2', await pg.evaluate(PROBE), flush=True)
        print('LOGS', logs[:15]); await b.close()
asyncio.run(main())

# Compares smoothness of two pages on a tablet-sized screen: frames per second and main-thread blocking while the map moves.
import asyncio, sys
from playwright.async_api import async_playwright
URLS = sys.argv[1].split(',')
MEASURE = """async(style)=>{const m=REAL.home;const lt=[];const po=new PerformanceObserver(l=>l.getEntries().forEach(e=>lt.push(e.duration)));
 try{po.observe({type:'longtask',buffered:false})}catch(e){}
 let frames=0,run=true;const tick=()=>{frames++;if(run)requestAnimationFrame(tick)};requestAnimationFrame(tick);
 const c=m.getCenter();const steps=[[0.02,0.01],[-0.03,0.02],[0.01,-0.03],[0.02,0.02],[-0.02,-0.01]];const t0=performance.now();
 for(const [dx,dy] of steps){m.easeTo({center:[c.lng+dx,c.lat+dy],zoom:15+Math.random(),duration:1400});await new Promise(r=>setTimeout(r,1500))}
 run=false;const dt=(performance.now()-t0)/1000;po.disconnect();
 return {fps:Math.round(frames/dt*10)/10,longTasks:lt.length,blockedMs:Math.round(lt.reduce((a,b)=>a+Math.max(0,b-50),0)),pixelRatio:m.getPixelRatio?m.getPixelRatio():null}}"""
async def main():
    async with async_playwright() as p:
        b = await p.chromium.launch(args=['--use-gl=angle','--use-angle=swiftshader','--enable-unsafe-swiftshader'])
        for style,q in [('satellite','auto'),('satellite','smooth')]:
            for url in URLS[-1:] if q=='smooth' else URLS:
                res=[]
                for run in range(2):
                    ctx = await b.new_context(viewport={'width':800,'height':1280}, device_scale_factor=2, is_mobile=True, has_touch=True, permissions=['geolocation'], geolocation={'latitude':33.3152,'longitude':44.3661})
                    pg = await ctx.new_page()
                    await pg.goto(url); await pg.evaluate(f"localStorage.setItem('navix.cfg',JSON.stringify({{perm:true,locAllowed:true,style:'{style}',view:'3d',mapQuality:'{q}'}}))")
                    await pg.reload(); await pg.wait_for_timeout(12000)
                    res.append(await pg.evaluate(MEASURE, style)); await ctx.close()
                print('PERF', style, q, url.split('/')[-1] or 'index', res, flush=True)
        await b.close()
asyncio.run(main())

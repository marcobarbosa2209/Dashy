
// JS port of the app's HERE client rules (iOS HereSpeedLimit.swift 1.0.2 = 'legacy'; 'new' adds trace + guard + verification)
import {dist} from './lib.mjs';
import {LimitGuard} from './guard.mjs';
const angleDiff=(a,b)=>{const d=Math.abs(a-b)%360; return d>180?360-d:d;};
export class Client {
  constructor(mode, ask){ this.mode=mode; this.ask=ask; this.odo=0; this.prev=null; this.cache=null; this.lastReqT=null; this.lastReqOdo=null; this.lastFailT=null; this.requests=0; this.respId=0; this.hist=[]; this.guard=new LimitGuard(); }
  traceParam(){
    // up to 3 earlier fixes, >= 70 m apart, within 400 m and 60 s, oldest first
    const out=[]; let lastOdo=this.odo;
    for (let i=this.hist.length-1;i>=0 && out.length<3;i--){ const h=this.hist[i]; if (this.t-h.t>60 || this.odo-h.odo>400) break; if (lastOdo-h.odo>=70 && h.course>=0){ out.unshift(h); lastOdo=h.odo; } }
    return out.map(h=>h.lat.toFixed(5)+','+h.lon.toFixed(5)+','+Math.round(h.course)).join(';');
  }
  rawLimit(){
    const c=this.cache; if(!c) return null;
    if (this.t-c.t>60) return null; const pos=this.odo-c.odo; if (pos<0||pos>1500) return null;
    const s=c.segs.find(s=>pos>=s.from&&pos<s.to); return s? s.kmh: null;
  }
  async fix(f){ // f: {t, lat, lon, course, kmh}
    this.t=f.t;
    if (this.prev){ const d=dist([this.prev.lat,this.prev.lon],[f.lat,f.lon]); if (f.kmh>=3.6) this.odo+=d; }
    this.prev=f;
    const courseValid=f.course>=0 && f.kmh>5;
    if (courseValid && this.cache && angleDiff(this.cache.course,f.course)>35){ this.cache=null; this.lastReqOdo=null; if (this.mode==='new') { this.guard.reset(); this.shownFrom=null; } }
    if (this.cache && (f.t-this.cache.t>60 || this.odo-this.cache.odo>1500)){ this.cache=null; this.lastReqOdo=null; }
    const needs = !this.cache || ((this.cache.segs.at(-1)?.to??0) - (this.odo-this.cache.odo) < 400);
    const verify = this.mode==='new' && this.guard.needsVerification;
    if (courseValid && (needs || verify)){
      const spacing = this.lastReqT==null || f.t-this.lastReqT>=5;
      const failSpacing = this.lastFailT==null || f.t-this.lastFailT>=5;
      const moved = this.lastReqOdo==null || this.odo-this.lastReqOdo >= (verify && !needs ? 50 : 150);
      if (spacing && failSpacing && moved){
        this.lastReqT=f.t; this.requests++;
        const q={lat:f.lat.toFixed(5), lon:f.lon.toFixed(5), course:String(Math.round(f.course)%360)};
        if (this.mode==='new' && process.env.NOTRACE!=='1'){ const tr=this.traceParam(); if (tr) q.trace=tr; }
        const r=await this.ask(q); (this.log||(this.log=[])).push({t:f.t, odo:Math.round(this.odo), trace:!!q.trace, verify: verify&&!needs, status:r.status, match:r.body?.match, reason:r.body?.reason, road:r.body?.road, ahead:(r.body?.ahead||[]).slice(0,3).map(a=>a.from+'-'+a.to+':'+a.kmh).join(' ')});
        const sentOdo=this.odo;
        if (r.status===200 && Array.isArray(r.body.ahead) && r.body.ahead.length){
          this.respId++; this.cache={segs:r.body.ahead.filter(a=>a.to>a.from), odo:sentOdo, t:f.t, course:f.course, id:this.respId}; this.lastReqOdo=sentOdo; this.lastFailT=null;
        } else { if (r.status===200) { this.cache=null; this.lastReqOdo=sentOdo; } this.lastFailT=f.t; this.lastBody=r.body; }
      }
    }
    this.hist.push({t:f.t, lat:f.lat, lon:f.lon, course:f.course, odo:this.odo}); if (this.hist.length>90) this.hist.shift();
    const raw=this.rawLimit();
    if (this.mode!=='new' || process.env.GUARD==='0') return raw;
    const holdAllowed = this.shownFrom!=null && f.t-this.shownFrom.t<=60 && this.odo-this.shownFrom.odo<=1500;
    const shown = this.guard.update(raw, this.cache?this.cache.id:-1, f.t, this.odo, f.kmh, holdAllowed);
    if (shown!=null && shown===raw && this.cache) this.shownFrom={t:this.cache.t, odo:this.cache.odo};
    if (shown==null) this.shownFrom=null;
    return shown;
  }
}

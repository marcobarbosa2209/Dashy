
import {KEY, getJSON, decode, dist, bearing, dest, cum} from './lib.mjs';
const kmh = s => typeof s.speedLimit==='number' ? Math.round(s.speedLimit*3.6/5)*5 : null;
const roadKey = s => ((s.routeNumbers||[]).map(x=>x.value).join('/')) || ((s.names||[])[0]?.value) || ('fc'+s.functionalClass);
// spans -> list of {from,to,kmh,key,fc} measured from polyline index startIdx at distance offset startD
export function spansAlong(pts, spans, startD){
  const c = cum(pts); const out=[];
  for (let i=0;i<spans.length;i++){ const s=spans[i]; const a=c[s.offset]; const b = i+1<spans.length ? c[spans[i+1].offset] : c[c.length-1];
    if (b <= startD) continue; out.push({from: Math.max(0,a-startD), to: b-startD, kmh: kmh(s), key: roadKey(s), fc: s.functionalClass}); }
  return out;
}
// project point onto polyline, searching from index i0; returns distance along
export function project(pts, p, i0=0){
  const c=cum(pts); let best=1e18, bd=0, bi=i0;
  for (let i=Math.max(0,i0); i<pts.length-1; i++){
    const a=pts[i], b=pts[i+1]; const kx=Math.cos(a[0]*Math.PI/180)*111320, ky=110540;
    const ax=0, ay=0, bx=(b[1]-a[1])*kx, by=(b[0]-a[0])*ky, px=(p[1]-a[1])*kx, py=(p[0]-a[0])*ky;
    const L=bx*bx+by*by; let t=L? (px*bx+py*by)/L : 0; t=Math.max(0,Math.min(1,t));
    const dx=px-bx*t, dy=py-by*t; const d=Math.hypot(dx,dy);
    if (d<best){ best=d; bd=c[i]+Math.sqrt(L)*t; bi=i; }
  }
  return {d: bd, off: best, i: bi};
}
const f6 = x => x.toFixed(6);
const SPANS='&return=polyline&spans=speedLimit,length,names,routeNumbers,functionalClass&apiKey=';
// M0: current production algorithm
export async function m0(cur, course, AHEAD=1200){
  const [dl,dn]=dest(cur, course, AHEAD);
  const url='https://router.hereapi.com/v8/routes?transportMode=car&routingMode=fast&origin='+f6(cur[0])+','+f6(cur[1])+';course='+Math.round(course)+'&destination='+f6(dl)+','+f6(dn)+SPANS+encodeURIComponent(KEY);
  const r=await getJSON(url); const sec=r.json?.routes?.[0]?.sections?.[0];
  if(!sec) return {status:r.status, ahead:[]};
  const pts=decode(sec.polyline); return {status:r.status, ahead: spansAlong(pts, sec.spans, 0), snap: dist(cur, pts[0])};
}
// M2: single point, course + radius candidate set; departure correction
export async function m2(cur, course, opts={}){
  const AHEAD=opts.ahead||1200, rad=opts.radius||30;
  const [dl,dn]=dest(cur, course, AHEAD);
  let url='https://router.hereapi.com/v8/routes?transportMode=car&routingMode=fast&origin='+f6(cur[0])+','+f6(cur[1])+';course='+Math.round(course)+';radius='+rad;
  url+='&destination='+f6(dl)+','+f6(dn)+(opts.destRadius?';radius='+opts.destRadius:'')+SPANS+encodeURIComponent(KEY);
  const r=await getJSON(url); const sec=r.json?.routes?.[0]?.sections?.[0];
  if(!sec) return {status:r.status, ahead:[]};
  const pts=decode(sec.polyline);
  // along-track offset of the departure relative to the driver
  const dep=pts[0]; const dd=dist(cur,dep); const b=bearing(cur,dep); const along = dd*Math.cos((b-course)*Math.PI/180);
  const ah = spansAlong(pts, sec.spans, 0).map(a=>({...a, from:a.from+along, to:a.to+along}));
  if (ah.length && ah[0].from>0) ah[0].from=0;
  return {status:r.status, ahead: ah, snap: dd};
}
// M3: trace with radius on every waypoint
export async function m3(trace, cur, course, opts={}){
  const AHEAD=opts.ahead||1200, rad=(opts.radius||30)+(opts.pen?';radiusPenalty='+opts.pen:'');
  const [dl,dn]=dest(cur, course, AHEAD);
  const o=trace[0];
  let url='https://router.hereapi.com/v8/routes?transportMode=car&routingMode=fast&origin='+f6(o[0])+','+f6(o[1])+';course='+Math.round(o[2])+';radius='+rad;
  for (const v of trace.slice(1)) url+='&via='+f6(v[0])+','+f6(v[1])+';course='+Math.round(v[2])+';radius='+rad+'!passThrough=true';
  url+='&via='+f6(cur[0])+','+f6(cur[1])+';course='+Math.round(course)+';radius='+rad+'!passThrough=true';
  url+='&destination='+f6(dl)+','+f6(dn)+(opts.destRadius?';radius='+opts.destRadius:'')+SPANS+encodeURIComponent(KEY);
  const r=await getJSON(url); const secs=r.json?.routes?.[0]?.sections;
  if(!secs) return {status:r.status, ahead:[], err: r.json?.title||r.text};
  let pts=[], spans=[];
  for (const s of secs){ const p=decode(s.polyline); const base=pts.length? pts.length-1:0; if(pts.length) p.shift(); pts=pts.concat(p); for (const sp of s.spans) spans.push({...sp, offset: sp.offset+base}); }
  let i0=0; for (const v of trace){ i0 = project(pts,[v[0],v[1]],i0).i; }
  const pr = project(pts, cur, i0);
  const traceLen = trace.reduce((s,v,i)=> i? s+dist(trace[i-1],v):0,0) + dist(trace[trace.length-1],cur);
  return {status:r.status, ahead: spansAlong(pts, spans, pr.d), snap: pr.off, detour: pr.d - traceLen};
}
// M1: trace-matched. trace = [[lat,lon,course],...] oldest first, excluding current.
export async function m1(trace, cur, course, opts={}){
  const AHEAD=opts.ahead||1200;
  const [dl,dn]=dest(cur, course, AHEAD);
  const o=trace[0];
  let url='https://router.hereapi.com/v8/routes?transportMode=car&routingMode=fast&origin='+f6(o[0])+','+f6(o[1])+';course='+Math.round(o[2]);
  for (const v of trace.slice(1)) url+='&via='+f6(v[0])+','+f6(v[1])+(opts.viaCourse!==false?';course='+Math.round(v[2]):'')+'!passThrough=true';
  url+='&via='+f6(cur[0])+','+f6(cur[1])+(opts.viaCourse!==false?';course='+Math.round(course):'')+'!passThrough=true';
  url+='&destination='+f6(dl)+','+f6(dn)+SPANS+encodeURIComponent(KEY);
  const r=await getJSON(url); const secs=r.json?.routes?.[0]?.sections;
  if(!secs) return {status:r.status, ahead:[], err: r.json?.title||r.text};
  let pts=[], spans=[];
  for (const s of secs){ const p=decode(s.polyline); const base=pts.length? pts.length-1:0; if(pts.length) p.shift(); pts=pts.concat(p); for (const sp of s.spans) spans.push({...sp, offset: sp.offset+base}); }
  // locate current point: project each trace point in order to keep monotonic
  let i0=0; for (const v of trace){ i0 = project(pts,[v[0],v[1]],i0).i; }
  const pr = project(pts, cur, i0);
  const c=cum(pts);
  const traceLen = trace.reduce((s,v,i)=> i? s+dist(trace[i-1],v):0,0) + dist(trace[trace.length-1],cur);
  return {status:r.status, ahead: spansAlong(pts, spans, pr.d), snap: pr.off, detour: pr.d - traceLen, secs: secs.length};
}

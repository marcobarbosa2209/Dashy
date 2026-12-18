
// Replay real Portuguese motorway / road traces (polylines + reference limits from HERE routing, in all.json) through the app's
// client rules (legacy = iOS/Android HERE client as shipped in 1.0.2 / 1.4.0; new = trace + LimitGuard) against a backend, and
// report the share of driven distance with a wrong limit on screen, with no limit, wrong episodes and requests per hour.
// The simulated car drives at ~0.97 x the reference limit, 1 fix/s, GPS error AR(1) with sigma metres (+ constant bias), course noise 3 deg.
// usage: HERE_ENV=/path/to/here.env node replay.mjs all.json <names,comma|all> <local:/abs/path/api/speed.js | live:https://dashy-dashcam.com/api/speed> <legacy|new> <sigma> <bias> <out.json>
//   here.env holds HERE_API_KEY=... and DASHY_APP_TOKEN=... (never commit it). live: mode is throttled to 1 request / 1.6 s.
//   Exit code 0; read the JSON summary printed on stdout (wrongPct, nonePct, wrongEpisodes, reqPerHour) and per-corridor episodes in out.json.
//   Corridors: A28N A28S A3N A1S A1N VCI_E VCI_W A41E(A4/VRI) A20S (motorways), N13N N14N N109S N12VCIparallel, 4 exits, 6 side-street routes.
import fs from 'node:fs';
import {cum, at, dist, TOKEN} from './lib.mjs';
import {spansAlong} from './method.mjs';
import {load, call} from './local_handler.mjs';
import {Client} from './client.mjs';
const [,, corrFile, names, backend, mode, sigmaS, biasS, outFile] = process.argv;
const sigma=+sigmaS, bias=+biasS;
const C=JSON.parse(fs.readFileSync(corrFile,'utf8'));
let seed=+(process.env.SEED||777); const rnd=()=>{ seed=(seed*1103515245+12345)%2147483648; return seed/2147483648; };
const gauss=()=>{ let u=rnd()||1e-9, v=rnd(); return Math.sqrt(-2*Math.log(u))*Math.cos(2*Math.PI*v); };
let calls=0, upstream=0;
let ask;
if (backend.startsWith('local:')){
  const h=load(backend.slice(6)); const ip='10.9.'+Math.floor(Math.random()*250)+'.'+Math.floor(Math.random()*250);
  const realFetch=globalThis.fetch; globalThis.fetch=(u,o)=>{ if(String(u).includes('hereapi.com')) upstream++; return realFetch(u,o); };
  ask=async q=>{ calls++; const r=await call(h,q,'10.8.'+(calls>>8)+'.'+(calls&255)); if (r.status!==200) { report.errors=(report.errors||0)+1; report.lastErr=r.status+' '+JSON.stringify(r.body); } return r; };
} else {
  const base=backend.slice(5); let lastT=0;
  ask=async q=>{ const wait=1600-(Date.now()-lastT); if (wait>0) await new Promise(r=>setTimeout(r,wait)); lastT=Date.now(); calls++;
    const r=await fetch(base+'?'+new URLSearchParams(q),{headers:{'x-dashy-token':TOKEN}}); let b=null; try{b=await r.json()}catch{}; return {status:r.status, body:b||{}}; };
}
const report={backend: backend.startsWith('local:')? 'local '+backend.split('/').pop() : 'live', mode, sigma, bias, corridors:{}};
const list = names==='all'? Object.keys(C) : names.split(',');
for (const name of list){
  const cor=C[name]; if(!cor||cor.error) continue;
  const truth=spansAlong(cor.pts,cor.spans,0); const c=cum(cor.pts); const L=c[c.length-1];
  const truthAt=d=>truth.find(s=>d>=s.from&&d<s.to);
  const nearB=d=>truth.some(s=>Math.abs(s.from-d)<40);
  const cl=new Client(mode, ask);
  let s=50, t=0, e=0; const st={fixes:0, scored:0, wrong:0, none:0, wrongM:0, noneM:0, scoredM:0}; const episodes=[]; let ep=null;
  while (s < L-50){
    const tr=truthAt(s); const lim=tr?.kmh??50; const v=process.env.CONST_SPEED? +process.env.CONST_SPEED : Math.max(25, Math.min(lim,130)*0.97);
    const a=at(cor.pts,c,s); const a2=at(cor.pts,c,Math.min(L,s+15)), a1=at(cor.pts,c,Math.max(0,s-15));
    const brgTrue=(Math.atan2(Math.sin((a2.p[1]-a1.p[1])*Math.PI/180)*Math.cos(a2.p[0]*Math.PI/180), Math.cos(a1.p[0]*Math.PI/180)*Math.sin(a2.p[0]*Math.PI/180)-Math.sin(a1.p[0]*Math.PI/180)*Math.cos(a2.p[0]*Math.PI/180)*Math.cos((a2.p[1]-a1.p[1])*Math.PI/180))*180/Math.PI+360)%360;
    e = 0.95*e + Math.sqrt(1-0.9025)*sigma*gauss();
    const off=e+bias, perp=(brgTrue+90)*Math.PI/180;
    const p=[a.p[0]+off*Math.cos(perp)/110540, a.p[1]+off*Math.sin(perp)/(111320*Math.cos(a.p[0]*Math.PI/180))];
    const course=(brgTrue+gauss()*3+360)%360;
    const shown=await cl.fix({t, lat:p[0], lon:p[1], course, kmh:v}); if (cl.log && cl.log.length && cl.log.at(-1).s==null) cl.log.at(-1).s=Math.round(s);
    const step=v/3.6;
    st.fixes++;
    if (tr && !nearB(s)){
      st.scored++; st.scoredM+=step;
      if (shown==null){ st.none++; st.noneM+=step; }
      else if (shown!==tr.kmh){ st.wrong++; st.wrongM+=step; }
    }
    const bad = tr && shown!=null && shown!==tr.kmh && !nearB(s);
    if (bad){ if(!ep||ep.shown!==shown) { ep={from:Math.round(s), len:0, shown, truth:tr.kmh, road:tr.key, at:[+p[0].toFixed(5),+p[1].toFixed(5)]}; episodes.push(ep);} ep.len+=step; } else ep=null;
    s+=step; t+=1;
  }
  const mk={}; for (const l of (cl.log||[])) mk[l.match]=(mk[l.match]||0)+1;
  report.corridors[name]={matches:mk, log: process.env.LOG? cl.log : undefined,km:+(L/1000).toFixed(1), minutes:+(t/60).toFixed(1), requests:cl.requests, reqPerHour:Math.round(cl.requests/(t/3600)), wrongPct:+(100*st.wrongM/st.scoredM).toFixed(2), nonePct:+(100*st.noneM/st.scoredM).toFixed(2), wrongEpisodes:episodes.length, episodes:episodes.map(e=>({...e,len:Math.round(e.len)}))};
}
const tot=Object.values(report.corridors);
report.total={requests: tot.reduce((a,b)=>a+b.requests,0), backendCalls:calls, hereCalls:upstream||undefined,
  wrongPct:+(tot.reduce((a,b)=>a+b.wrongPct*b.km,0)/tot.reduce((a,b)=>a+b.km,0)).toFixed(2),
  nonePct:+(tot.reduce((a,b)=>a+b.nonePct*b.km,0)/tot.reduce((a,b)=>a+b.km,0)).toFixed(2),
  wrongEpisodes: tot.reduce((a,b)=>a+b.wrongEpisodes,0), km:+tot.reduce((a,b)=>a+b.km,0).toFixed(1), reqPerHour: Math.round(tot.reduce((a,b)=>a+b.requests,0)/(tot.reduce((a,b)=>a+b.minutes,0)/60))};
fs.writeFileSync(outFile, JSON.stringify(report,null,1));
console.log(JSON.stringify(report.total));

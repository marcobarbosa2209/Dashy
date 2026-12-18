
import fs from 'node:fs';
import {KEY, getJSON, decode, cum} from './lib.mjs';
const C = JSON.parse(process.argv[2]);
const out = {};
for (const [name, o, d] of C) {
  const url = 'https://router.hereapi.com/v8/routes?transportMode=car&routingMode='+(process.env.RMODE||'fast')+'&origin='+o+'&destination='+d+(process.env.AVOID?'&avoid[features]=controlledAccessHighway':'')+'&return=polyline&spans=speedLimit,length,names,routeNumbers,functionalClass&apiKey='+encodeURIComponent(KEY);
  const r = await getJSON(url);
  const sec = r.json?.routes?.[0]?.sections;
  if (!sec) { out[name] = {error: r.status}; continue; }
  // concatenate sections
  let pts=[], spans=[];
  for (const s of sec){ const p=decode(s.polyline); const base=pts.length? pts.length-1:0; if(pts.length) p.shift(); pts=pts.concat(p); for (const sp of s.spans) spans.push({...sp, offset: sp.offset+base}); }
  out[name] = {pts, spans};
}
fs.writeFileSync(process.argv[3], JSON.stringify(out));
const summ = {};
for (const [k,v] of Object.entries(out)) { if (v.error) { summ[k]=v; continue; } const c=cum(v.pts); const rn={}; for (const s of v.spans){ const n=(s.routeNumbers||[]).map(x=>x.value).join('/')||((s.names||[])[0]?.value)||'-'; rn[n]=(rn[n]||0)+s.length; } summ[k]={km:(c[c.length-1]/1000).toFixed(1), roads:Object.entries(rn).sort((a,b)=>b[1]-a[1]).slice(0,6).map(([n,l])=>n+':'+(l/1000).toFixed(1))}; }
console.log(JSON.stringify(summ,null,1));


import fs from 'node:fs';
const env = Object.fromEntries(fs.readFileSync(process.env.HERE_ENV,'utf8').split('\n').filter(l=>l.includes('=')).map(l=>[l.slice(0,l.indexOf('=')).trim(), l.slice(l.indexOf('=')+1).trim()]));
export const KEY = env.HERE_API_KEY, TOKEN = env.DASHY_APP_TOKEN;
const T='ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789-_';
export function decode(s){
  const vals=[]; let res=0, mul=1;
  for (const ch of s){ const v=T.indexOf(ch); res += (v & 31)*mul; if (v & 32){ mul*=32; } else { vals.push(res); res=0; mul=1; } }
  const ver=vals[0], h=vals[1]; const prec=h&15, third=(h>>4)&7; const f=Math.pow(10,prec);
  const dim = third?3:2; const pts=[]; let la=0, lo=0;
  const z = u => (u % 2) ? -(u+1)/2 : u/2;
  for (let i=2;i+dim-1<vals.length;i+=dim){ la+=z(vals[i]); lo+=z(vals[i+1]); pts.push([la/f, lo/f]); }
  return pts;
}
const Rad=Math.PI/180;
export function dist(a,b){ const R=6371000; const dLa=(b[0]-a[0])*Rad, dLo=(b[1]-a[1])*Rad; const x=Math.sin(dLa/2)**2+Math.cos(a[0]*Rad)*Math.cos(b[0]*Rad)*Math.sin(dLo/2)**2; return 2*R*Math.asin(Math.sqrt(x)); }
export function bearing(a,b){ const y=Math.sin((b[1]-a[1])*Rad)*Math.cos(b[0]*Rad); const x=Math.cos(a[0]*Rad)*Math.sin(b[0]*Rad)-Math.sin(a[0]*Rad)*Math.cos(b[0]*Rad)*Math.cos((b[1]-a[1])*Rad); return (Math.atan2(y,x)/Rad+360)%360; }
export function dest(p,brg,m){ const R=6371000,d=m/R,b=brg*Rad,p1=p[0]*Rad,l1=p[1]*Rad; const p2=Math.asin(Math.sin(p1)*Math.cos(d)+Math.cos(p1)*Math.sin(d)*Math.cos(b)); const l2=l1+Math.atan2(Math.sin(b)*Math.sin(d)*Math.cos(p1),Math.cos(d)-Math.sin(p1)*Math.sin(p2)); return [p2/Rad,l2/Rad]; }
export async function getJSON(url, tries=3){
  for (let i=0;i<tries;i++){
    try { const r=await fetch(url,{signal:AbortSignal.timeout(10000)}); const t=await r.text(); let j=null; try{j=JSON.parse(t)}catch{}; if (r.status===429){ await new Promise(r=>setTimeout(r,2000*(i+1))); continue; } return {status:r.status, json:j, text:j?null:t.slice(0,300)}; }
    catch(e){ if(i===tries-1) return {status:0, error:String(e)}; }
  }
  return {status:429};
}
export const redact = s => String(s).split(KEY).join('<key>').split(TOKEN).join('<token>');
// cumulative distances
export function cum(pts){ const c=[0]; for(let i=1;i<pts.length;i++) c.push(c[i-1]+dist(pts[i-1],pts[i])); return c; }
export function at(pts,c,d){ // point + bearing at distance d
  let i=1; while(i<pts.length-1 && c[i]<d) i++;
  const seg=c[i]-c[i-1]||1e-9, f=Math.max(0,Math.min(1,(d-c[i-1])/seg));
  const p=[pts[i-1][0]+(pts[i][0]-pts[i-1][0])*f, pts[i-1][1]+(pts[i][1]-pts[i-1][1])*f];
  // bearing over +-30 m for a realistic GPS course
  return {p, idx:i-1, brg: bearing(pts[i-1],pts[i])};
}
export async function pool(items, n, fn){ const out=new Array(items.length); let k=0; await Promise.all(Array.from({length:n},async()=>{ while(k<items.length){ const i=k++; out[i]=await fn(items[i],i); } })); return out; }

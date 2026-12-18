// GET /api/speed?lat=..&lon=..&course=..[&trace=lat,lon,course;lat,lon,course;...]
//   -> { ahead: [{from, to, kmh}], source: "here", match, road }
// Posted speed limits for the road the driver is ON and the stretch ahead ON THAT SAME ROAD, from HERE Routing v8.
// The HERE key and the app token live in Vercel environment variables, never in the apps.
//
// Map matching (why it is not just "nearest road"): HERE snaps a plain origin to the nearest link and ignores the course for the
// link choice, so under an overpass, next to a ramp or a parallel road it often starts the route on the wrong road (30/40/50 on a
// 120 motorway). Instead we ask for a route THROUGH the driver's recent positions, every waypoint with its course and a 30 m
// candidate radius, so the router has to pick links that are connected along the driven path (a light version of HMM map
// matching: candidates per point, cost = route between them). Clients that send no trace (1.0.2) get a synthetic previous point
// 60 m behind along their course, which gives most of the same benefit. The answer is then cut where the route leaves the
// road the driver was on, so an exit ramp or a side street ahead never shows up as the "limit ahead".
const AHEAD_M = 1200;     // destination straight ahead along the course
const MAX_M = 1500;       // never return more than this
const RADIUS_M = 30;      // candidate radius for every waypoint
const BACK_M = 60;        // synthetic previous point for clients without a trace
const MAX_TRACE = 3;      // previous positions used (oldest first)
const MAX_SNAP_M = 35;    // current point farther than this from the matched route -> reject
const MAX_DETOUR_M = 150; // matched route longer than the trace by more than this -> reject (jumped to another road and back)
const cache = new Map();
const hits = new Map();
const R_E = 6371000, RAD = Math.PI / 180;

function dest(lat, lon, bearingDeg, meters) {
  const d = meters / R_E, b = bearingDeg * RAD, p1 = lat * RAD, l1 = lon * RAD;
  const p2 = Math.asin(Math.sin(p1) * Math.cos(d) + Math.cos(p1) * Math.sin(d) * Math.cos(b));
  const l2 = l1 + Math.atan2(Math.sin(b) * Math.sin(d) * Math.cos(p1), Math.cos(d) - Math.sin(p1) * Math.sin(p2));
  return [p2 / RAD, l2 / RAD];
}
function dist(a, b) {
  const dLa = (b[0] - a[0]) * RAD, dLo = (b[1] - a[1]) * RAD;
  const x = Math.sin(dLa / 2) ** 2 + Math.cos(a[0] * RAD) * Math.cos(b[0] * RAD) * Math.sin(dLo / 2) ** 2;
  return 2 * R_E * Math.asin(Math.min(1, Math.sqrt(x)));
}

// HERE flexible polyline (lat, lng; an optional third dimension is skipped)
const FP = "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789-_";
function decodePolyline(s) {
  const vals = []; let res = 0, mul = 1;
  for (let i = 0; i < s.length; i++) {
    const v = FP.indexOf(s[i]); if (v < 0) return [];
    res += (v & 31) * mul;
    if (v & 32) mul *= 32; else { vals.push(res); res = 0; mul = 1; }
  }
  if (vals.length < 2) return [];
  const h = vals[1], f = Math.pow(10, h & 15), dim = ((h >> 4) & 7) ? 3 : 2;
  const z = u => (u % 2) ? -(u + 1) / 2 : u / 2;
  const pts = []; let la = 0, lo = 0;
  for (let i = 2; i + dim - 1 < vals.length; i += dim) { la += z(vals[i]); lo += z(vals[i + 1]); pts.push([la / f, lo / f]); }
  return pts;
}

// Where the route first passes p, searching segments from index i0 on: the earliest passage within 15 m of the closest one.
// (A route that leaves the road and crosses back over the driver on a bridge passes p twice; the driver is at the first.)
function project(pts, cum, p, i0) {
  const c = [];
  for (let i = Math.max(0, i0); i < pts.length - 1; i++) {
    const a = pts[i], b = pts[i + 1], kx = Math.cos(a[0] * RAD) * 111320, ky = 110540;
    const bx = (b[1] - a[1]) * kx, by = (b[0] - a[0]) * ky, px = (p[1] - a[1]) * kx, py = (p[0] - a[0]) * ky;
    const L = bx * bx + by * by; let t = L ? (px * bx + py * by) / L : 0; t = Math.max(0, Math.min(1, t));
    c.push({ off: Math.hypot(px - bx * t, py - by * t), along: cum[i] + Math.sqrt(L) * t, i });
  }
  if (!c.length) return { along: 0, off: Infinity, i: i0 };
  const best = Math.min(...c.map(x => x.off));
  return c.find(x => x.off <= best + 15);
}

// "lat,lon,course;..." oldest first. Keeps points that are plausible previous positions: within 1500 m, at least 25 m apart,
// at least 25 m before the current point. Course < 0 or missing = unknown.
function parseTrace(s, cur) {
  if (typeof s !== "string" || !s || s.length > 600) return [];
  const out = [];
  for (const part of s.split(";").slice(-8)) {
    const [a, b, c] = part.split(",").map(Number);
    if (!isFinite(a) || !isFinite(b) || Math.abs(a) > 90 || Math.abs(b) > 180) continue;
    const course = isFinite(c) && c >= 0 ? c % 360 : -1;
    const p = [a, b, course];
    const dc = dist(p, cur);
    if (dc > 1500 || dc < 25) continue;
    if (out.length && dist(out[out.length - 1], p) < 25) continue;
    out.push(p);
  }
  return out.slice(-MAX_TRACE);
}

const f6 = x => x.toFixed(6);
const wp = (p, course) => f6(p[0]) + "," + f6(p[1]) + (course >= 0 ? ";course=" + Math.round(course) % 360 : "") + ";radius=" + RADIUS_M;
const tokensOf = s => {
  const t = new Set();
  for (const r of s.routeNumbers || []) if (r && r.value) t.add(String(r.value).trim());
  for (const n of s.names || []) if (n && n.value) t.add(String(n.value).trim());
  return t;
};
const kmhOf = s => { const v = typeof s.maxSpeed === "number" ? s.maxSpeed : s.speedLimit; return typeof v === "number" && v > 0 && v < 100 ? Math.round(v * 3.6 / 5) * 5 : null; };
const sameRoad = (a, b) => {
  if (a.tok.size && b.tok.size) { for (const x of b.tok) if (a.tok.has(x)) return true; return false; }
  if (!a.tok.size && !b.tok.size) return a.fc === b.fc;
  return !b.tok.size && typeof b.fc === "number" && typeof a.fc === "number" && b.fc <= a.fc; // unnamed piece of an equal or more important class (bridge, tunnel)
};

// One HERE request through [...prev, cur] then straight ahead. Returns the matched result or {reject}.
async function matchRoute(prev, cur, course, key, timeoutMs, real, viaCur) {
  const [dl, dn] = dest(cur[0], cur[1], course, AHEAD_M);
  let url = "https://router.hereapi.com/v8/routes?transportMode=car&routingMode=fast&origin=" + wp(prev[0], prev[0][2]);
  for (const v of prev.slice(1)) url += "&via=" + wp(v, v[2]) + "!passThrough=true";
  if (viaCur) url += "&via=" + wp(cur, course) + "!passThrough=true";
  url += "&destination=" + f6(dl) + "," + f6(dn) +
    "&return=polyline&spans=maxSpeed,speedLimit,names,routeNumbers,functionalClass&apiKey=" + encodeURIComponent(key);
  const r = await fetch(url, { signal: AbortSignal.timeout(timeoutMs) });
  if (!r.ok) return { upstream: r.status };
  const j = await r.json();
  const secs = j.routes && j.routes[0] && j.routes[0].sections;
  if (!secs || !secs.length) return { reject: "no route" };
  let pts = [], spans = [];
  for (const s of secs) {
    const p = decodePolyline(s.polyline || ""); if (!p.length) return { reject: "bad polyline" };
    const base = pts.length ? pts.length - 1 : 0; if (pts.length) p.shift();
    pts = pts.concat(p);
    for (const sp of s.spans || []) spans.push(Object.assign({}, sp, { offset: sp.offset + base }));
  }
  if (pts.length < 2 || !spans.length) return { reject: "empty" };
  const cum = [0]; for (let i = 1; i < pts.length; i++) cum.push(cum[i - 1] + dist(pts[i - 1], pts[i]));
  let i0 = 0, lastPrev = null;
  for (const v of prev) { lastPrev = project(pts, cum, v, i0); i0 = lastPrev.i; }
  const pc = project(pts, cum, cur, i0);
  let traceLen = 0; for (let i = 1; i < prev.length; i++) traceLen += dist(prev[i - 1], prev[i]); traceLen += dist(prev[prev.length - 1], cur);
  const detour = pc.along - traceLen;
  if (pc.off > MAX_SNAP_M || detour > MAX_DETOUR_M) return { reject: "snap " + Math.round(pc.off) + " detour " + Math.round(detour) };
  // spans as stretches along the polyline
  const st = spans.map((s, i) => ({ a: cum[Math.min(s.offset, pts.length - 1)], b: i + 1 < spans.length ? cum[Math.min(spans[i + 1].offset, pts.length - 1)] : cum[cum.length - 1], kmh: kmhOf(s), tok: tokensOf(s), fc: s.functionalClass, name: (s.routeNumbers && s.routeNumbers[0] && s.routeNumbers[0].value) || (s.names && s.names[0] && s.names[0].value) || "" }));
  const at = d => st.find(s => d >= s.a && d < s.b) || st[st.length - 1];
  const here = at(pc.along);
  // The road being driven: the road under the last REAL previous position (a synthetic point is not evidence of anything).
  // After a real turn (course changed by more than 30 deg since that point) the driver is on a new road: anchor on it.
  const lp = prev[prev.length - 1];
  const turned = lp[2] < 0 || angleDiff(lp[2], course) > 30;
  const anchor = real && !turned && lastPrev.off <= MAX_SNAP_M ? at(lastPrev.along) : here;
  // heading change of the route where each stretch starts (20 m before vs 20 m after), to tell "road continues under a new name"
  // from "route turns into another street"
  const pointAt = d => { let i = 1; while (i < pts.length - 1 && cum[i] < d) i++; const seg = cum[i] - cum[i - 1] || 1e-9, f = Math.max(0, Math.min(1, (d - cum[i - 1]) / seg)); return [pts[i - 1][0] + (pts[i][0] - pts[i - 1][0]) * f, pts[i - 1][1] + (pts[i][1] - pts[i - 1][1]) * f]; };
  for (const s of st) { const b1 = bearing(pointAt(s.a - 20), pointAt(s.a)), b2 = bearing(pointAt(s.a), pointAt(s.a + 20)); s.turn = angleDiff(b1, b2); }
  return { st, anchor, here, along: pc.along };
}
function bearing(a, b) {
  const y = Math.sin((b[1] - a[1]) * RAD) * Math.cos(b[0] * RAD);
  const x = Math.cos(a[0] * RAD) * Math.sin(b[0] * RAD) - Math.sin(a[0] * RAD) * Math.cos(b[0] * RAD) * Math.cos((b[1] - a[1]) * RAD);
  return (Math.atan2(y, x) / RAD + 360) % 360;
}
function angleDiff(a, b) { const d = Math.abs(a - b) % 360; return d > 180 ? 360 - d : d; }
// Motorways and expressways: an exit ramp leaves almost straight, so only the road's own name/number counts there.
const fastRoad = s => (typeof s.fc === "number" && s.fc <= 2) || [...s.tok].some(t => /^(A|IC|IP|VRI|E)\d/.test(t));

function aheadFrom(m) {
  // Walk forward from the driver's position while the route stays on the anchor road; stop at the first piece that is not on it.
  const ahead = [];
  if (!sameRoad(m.anchor, m.here)) return { ahead, onRoad: false };
  let road = m.anchor, prev = m.here;
  for (const s of m.st) {
    if (s.b <= m.along) continue;
    if (!sameRoad(road, s)) {
      // A town road that goes on straight under another name with a similar class is still the road ahead.
      const continues = !fastRoad(road) && !fastRoad(s) && s.turn < 25 && typeof s.fc === "number" && typeof prev.fc === "number" && Math.abs(s.fc - prev.fc) <= 1;
      if (!continues) break;
      road = s;
    }
    prev = s;
    const from = Math.max(0, s.a - m.along), to = Math.min(MAX_M, s.b - m.along);
    if (from >= MAX_M) break;
    if (s.kmh == null) break;                         // unknown limit: stop rather than guess
    const last = ahead[ahead.length - 1];
    if (last && last.kmh === s.kmh && last.to === Math.round(from)) last.to = Math.round(to);
    else ahead.push({ from: Math.round(from), to: Math.round(to), kmh: s.kmh });
  }
  return { ahead: ahead.filter(a => a.to > a.from), onRoad: true };
}

function limited(ip) {
  const minute = Math.floor(Date.now() / 60000), k = ip + ":" + minute;
  const n = (hits.get(k) || 0) + 1;
  hits.set(k, n);
  if (hits.size > 5000) for (const key of hits.keys()) { if (!key.endsWith(":" + minute)) hits.delete(key); }
  return n > 40;
}

async function lookup(lat, lon, course, traceStr, key) {
  const cur = [lat, lon];
  const trace = parseTrace(traceStr, cur);
  const synthetic = () => { const b = dest(lat, lon, (course + 180) % 360, BACK_M); return [[b[0], b[1], course]]; };
  // 1. through the real trace and the current point; 2. through a synthetic point behind and the current point;
  // 3. through the previous point(s) only, then the current point is projected onto that route. The third one catches the case
  //    where the current point itself snaps to a bridge right above the driver (the detour check rejects 1 and 2 there).
  const attempts = trace.length ? [["trace", trace, true], ["point", synthetic(), true], ["trace", trace, false]]
                                : [["point", synthetic(), true], ["point", synthetic(), false]];
  let lastReason = "";
  for (let k = 0; k < attempts.length; k++) {
    const [kind, prev, viaCur] = attempts[k];
    const m = await matchRoute(prev, cur, course, key, k === 0 ? 3000 : 1500, kind === "trace", viaCur);
    if (m.upstream) return { upstream: m.upstream };
    if (m.reject) { lastReason = m.reject; continue; }
    const { ahead, onRoad } = aheadFrom(m);
    return { v: { ahead, source: "here", match: onRoad ? kind : kind + "-offroad", road: m.here.name } };
  }
  return { v: { ahead: [], source: "here", match: "none", reason: lastReason } };
}

module.exports = async (req, res) => {
  res.setHeader("Cache-Control", "no-store");
  const appToken = process.env.DASHY_APP_TOKEN, hereKey = process.env.HERE_API_KEY;
  if (!appToken || !hereKey) return res.status(500).json({ error: "not configured" });
  if (req.headers["x-dashy-token"] !== appToken) return res.status(401).json({ error: "unauthorized" });
  const ip = (req.headers["x-forwarded-for"] || "").split(",")[0].trim() || "unknown";
  if (limited(ip)) return res.status(429).json({ error: "slow down" });

  const lat = parseFloat(req.query.lat), lon = parseFloat(req.query.lon);
  let course = parseFloat(req.query.course);
  if (!isFinite(lat) || !isFinite(lon) || Math.abs(lat) > 90 || Math.abs(lon) > 180) return res.status(400).json({ error: "bad position" });
  if (!isFinite(course) || course < 0) return res.status(400).json({ error: "course needed" });
  course = course % 360;
  const traceStr = typeof req.query.trace === "string" ? req.query.trace : "";

  // Only answers for clients without a trace are cached (an answer for a trace depends on the whole trace).
  const ck = traceStr ? null : lat.toFixed(4) + "," + lon.toFixed(4) + "," + Math.round(course / 15);
  const hit = ck && cache.get(ck);
  if (hit && Date.now() - hit.t < 5 * 60 * 1000) return res.status(200).json(hit.v);

  try {
    const r = await lookup(lat, lon, course, traceStr, hereKey);
    if (r.upstream) return res.status(502).json({ error: "upstream " + r.upstream });
    if (ck && r.v.ahead.length) {
      cache.set(ck, { t: Date.now(), v: r.v });
      if (cache.size > 2000) cache.delete(cache.keys().next().value);
    }
    return res.status(200).json(r.v);
  } catch (e) {
    return res.status(504).json({ error: "timeout" });
  }
};
module.exports._internals = { decodePolyline, parseTrace, aheadFrom, sameRoad, lookup, dest, dist };

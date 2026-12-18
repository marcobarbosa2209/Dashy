// GET /api/speed?lat=..&lon=..&course=..  ->  { ahead: [{from, to, kmh}], source: "here" }
// Looks up the posted speed limit for the road ahead of a driver using HERE Routing v8.
// The HERE key and the app token live in Vercel environment variables, never in the apps.
const AHEAD_M = 1200;
const cache = new Map();
const hits = new Map();

function dest(lat, lon, bearingDeg, meters) {
  const R = 6371000, d = meters / R, b = bearingDeg * Math.PI / 180;
  const p1 = lat * Math.PI / 180, l1 = lon * Math.PI / 180;
  const p2 = Math.asin(Math.sin(p1) * Math.cos(d) + Math.cos(p1) * Math.sin(d) * Math.cos(b));
  const l2 = l1 + Math.atan2(Math.sin(b) * Math.sin(d) * Math.cos(p1), Math.cos(d) - Math.sin(p1) * Math.sin(p2));
  return [p2 * 180 / Math.PI, l2 * 180 / Math.PI];
}

function limited(ip) {
  const minute = Math.floor(Date.now() / 60000), k = ip + ":" + minute;
  const n = (hits.get(k) || 0) + 1;
  hits.set(k, n);
  if (hits.size > 5000) for (const key of hits.keys()) { if (!key.endsWith(":" + minute)) hits.delete(key); }
  return n > 40;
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

  const ck = lat.toFixed(3) + "," + lon.toFixed(3) + "," + Math.round(course / 30);
  const hit = cache.get(ck);
  if (hit && Date.now() - hit.t < 10 * 60 * 1000) return res.status(200).json(hit.v);

  const [dlat, dlon] = dest(lat, lon, course, AHEAD_M);
  const url = "https://router.hereapi.com/v8/routes?transportMode=car&routingMode=fast" +
    "&origin=" + lat.toFixed(6) + "," + lon.toFixed(6) + ";course=" + Math.round(course) +
    "&destination=" + dlat.toFixed(6) + "," + dlon.toFixed(6) +
    "&return=polyline&spans=speedLimit,length&apikey=" + encodeURIComponent(hereKey);
  try {
    const r = await fetch(url, { signal: AbortSignal.timeout(6000) });
    if (!r.ok) return res.status(502).json({ error: "upstream " + r.status });
    const j = await r.json();
    const sec = j.routes && j.routes[0] && j.routes[0].sections && j.routes[0].sections[0];
    if (!sec || !sec.spans) return res.status(200).json({ ahead: [], source: "here" });
    let pos = 0;
    const ahead = [];
    for (const s of sec.spans) {
      const len = s.length || 0;
      if (typeof s.speedLimit === "number") {
        const kmh = Math.round(s.speedLimit * 3.6 / 5) * 5;
        const last = ahead[ahead.length - 1];
        if (last && last.kmh === kmh && last.to === pos) last.to = pos + len;
        else ahead.push({ from: Math.round(pos), to: Math.round(pos + len), kmh });
      }
      pos += len;
    }
    const MAX_M = 1500;
    const trimmed = ahead.filter(a => a.from < MAX_M).map(a => ({ from: a.from, to: Math.min(a.to, MAX_M), kmh: a.kmh }));
    const v = { ahead: trimmed, source: "here" };
    cache.set(ck, { t: Date.now(), v });
    if (cache.size > 2000) cache.delete(cache.keys().next().value);
    return res.status(200).json(v);
  } catch (e) {
    return res.status(504).json({ error: "timeout" });
  }
};

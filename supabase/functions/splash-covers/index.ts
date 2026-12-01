// Bingr splash-covers (build 211): openbaar, zonder login. De apps (iOS, iPadOS, tvOS, macOS, Android, Android TV) halen hier
// de 10 populairste films en 10 populairste series van de week op voor de splash en het inlogscherm.
//   GET  -> 200 {ok, week, movies:[{id,title,poster}], tv:[{id,title,poster}]}   (poster = https://image.tmdb.org/t/p/w500/…)
//   405 method · 429 rate_limited · 502 upstream · 503 not_configured
// TMDB-sleutel: function-secret BINGR_TMDB_API_KEY (zelfde als title-meta); nooit in een antwoord of log. Het antwoord wordt
// 12 uur onthouden en door de CDN 6 uur gecachet; geen IP-adressen in een log (limiet 30 per minuut, gehasht met een zout).
import { build, toCovers } from "./logic.ts";
import { Limiter, tmdbAuth } from "../title-meta/logic.ts";
import { clientIp } from "../_shared/ip.ts";

const API = "https://api.themoviedb.org/3";
const KEY = Deno.env.get("BINGR_TMDB_API_KEY") ?? "";
const CORS = {
  "Access-Control-Allow-Origin": "*",
  "Access-Control-Allow-Methods": "GET, OPTIONS",
  "Access-Control-Allow-Headers": "authorization, x-client-info, apikey, content-type",
  "Access-Control-Max-Age": "86400",
};
const limiter = new Limiter(30, 60_000);
const SALT = crypto.getRandomValues(new Uint8Array(16));
let cached: { at: number; body: string } | null = null;
const TTL = 12 * 3600_000;

function json(status: number, body: unknown, cc: string): Response {
  return new Response(typeof body === "string" ? body : JSON.stringify(body), {
    status,
    headers: { ...CORS, "Content-Type": "application/json; charset=utf-8", "Cache-Control": cc, "X-Robots-Tag": "noindex" },
  });
}

async function tmdb(path: string): Promise<unknown> {
  const a = tmdbAuth(KEY);
  const u = new URL(API + path);
  u.searchParams.set("language", "nl-NL");
  if (a.param) u.searchParams.set("api_key", a.param);
  const r = await fetch(u, { headers: { Accept: "application/json", ...(a.header ? { Authorization: a.header } : {}) }, signal: AbortSignal.timeout(6000) });
  if (!r.ok) { await r.body?.cancel(); throw new Error(`tmdb_${r.status}`); }
  return await r.json();
}

async function ipKey(req: Request): Promise<string> {
  const d = await crypto.subtle.digest("SHA-256", new Uint8Array([...SALT, ...new TextEncoder().encode(clientIp(req))]));
  return btoa(String.fromCharCode(...new Uint8Array(d).slice(0, 12)));
}

Deno.serve(async (req) => {
  if (req.method === "OPTIONS") return new Response(null, { status: 204, headers: CORS });
  if (req.method !== "GET" && req.method !== "HEAD") return json(405, { error: "method" }, "no-store");
  const now = Date.now();
  if (cached && now - cached.at < TTL) return json(200, cached.body, "public, max-age=3600, s-maxage=21600");
  if (!limiter.allow(await ipKey(req), now)) return json(429, { error: "rate_limited" }, "no-store");
  if (!tmdbAuth(KEY).header && !tmdbAuth(KEY).param) return json(503, { error: "not_configured" }, "no-store");
  try {
    const [m, t] = await Promise.all([tmdb("/trending/movie/week"), tmdb("/trending/tv/week")]);
    const out = build(toCovers(m, "movie"), toCovers(t, "tv"), new Date(now));
    if (!out) return json(502, { error: "upstream" }, "no-store");
    cached = { at: now, body: JSON.stringify(out) };
    return json(200, cached.body, "public, max-age=3600, s-maxage=21600");
  } catch {
    if (cached) return json(200, cached.body, "public, max-age=600"); // liever een oude lijst dan niets
    return json(502, { error: "upstream" }, "no-store"); // geen details in het antwoord of het log
  }
});

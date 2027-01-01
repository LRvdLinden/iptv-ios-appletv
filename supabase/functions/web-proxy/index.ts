// Bingr: proxy voor de webspeler (build 62). IPTV-servers sturen zelden CORS-headers en draaien vaak op http; een
// https-pagina (bingr.online) mag niets van http laden (mixed content). De proxy haalt het op aan de serverkant.
//
// POST /functions/v1/web-proxy, headers `apikey` en `Authorization: Bearer <access_token>`:
//   {url, range?}       body van `url` (http of https), gestreamd; range bv. "bytes=0-1048575"
//   {action:"token"}    → {token, expires_at}: kort geldig (6 uur) token voor de GET-vorm
//   {action:"ping"}     → {ok:true}: statuscontrole, zonder inloggen
//   {action:"os", path, method?, query?, body?, token?, host?} (build 91) → doorgeefluik naar de OpenSubtitles-API
//                       (de browser mag die zelf niet aanroepen: geen CORS). Alleen api./vip-api.opensubtitles.com en
//                       de paden /login, /logout, /subtitles, /download en /infos/user; de API-sleutel en user-agent
//                       zet de proxy zelf (BINGR_OPENSUBTITLES_API_KEY). Antwoord: status en body van OpenSubtitles.
//   {action:"osfile", url} (build 91) → ondertitelbestand van een downloadlink van OpenSubtitles (max. 5 MB)
//   {action:"probe", url} → JSON voor de diagnose van de webspeler (build 82): status, content-type, lengte, of de
//                       server Range kent, doorverwijzingen (alleen hosts, nooit het pad met inloggegevens of token)
//                       en de eerste 64 KB als base64 (om container en codecs te herkennen; ook HLS-controle)
// GET /functions/v1/web-proxy?u=<base64url van de URL>&t=<token>[&s=<handtekening>]
//   voor <video>, hls.js en Safari's eigen HLS-speler (die geen headers kunnen meesturen). De Range-header van de
//   browser gaat mee, begrensd tot 8 MB per aanvraag; negeert de server Range, dan maakt de proxy zelf de 206.
//   HLS-afspeellijsten worden herschreven: elke URI wordt een GET-URL van de proxy (met `s`).
//   build 102: CORS `*` voor de GET-vorm (en de preflight ervan), voor AirPlay/Chromecast-ontvangers; POST blijft beperkt.
// Alleen hosts uit de eigen servers van het account (get_sources: m3uURL, epgURL, serverURL) mogen, plus subdomeinen
// van hetzelfde domein; of een URL die de proxy zelf in een afspeellijst zette (`s` = HMAC over gebruiker + URL).
// Doorverwijzingen (max. 5, http of https) volgt de proxy zelf, ook naar andere hosts, maar nooit naar interne
// adressen; het eindadres staat in `X-Final-URL`. Build 82: dezelfde user-agent als de apps; geeft het eindadres na een
// doorverwijzing een fout (vaak een token dat aan het IP-adres van de eerste aanvraag vastzit), dan één keer de hele
// keten opnieuw; breekt de browser af, dan ook de aanvraag naar de server (IPTV-abonnementen staan vaak maar één
// verbinding toe); kent de server geen Range, dan stroomt een open bereik (bytes=N-) in één keer door in plaats van
// in stukken van 8 MB (die elk weer vanaf het begin moeten downloaden). Diagnose-headers: X-Upstream-Status,
// X-Upstream-Range (yes/no), X-Redirect-Hosts.
// Antwoord: de body van de server, gestreamd, met dezelfde status (200/206/4xx/5xx) en content-type, content-length,
// content-range, accept-ranges. Fouten van de proxy zelf zijn JSON {error}:
//   400 bad_json/bad_url/bad_range · 401 not_signed_in/bad_token/user_banned · 403 host_not_allowed · 405 method_not_allowed
//   413 too_large (> 200 MB) · 416 (bereik voorbij het einde) · 429 rate_limited/quota_exceeded · 503 unavailable
//   · 502 (spoedfix 25-10-2026: per stap) dns_failed, connect_refused, connect_reset, connect_failed, tls_failed, no_response,
//     bad_response, upstream_failed, range_not_supported · 504 timeout, connect_timeout, tls_timeout
//   Een fout van de server van de gebruiker zelf komt ongewijzigd door, met X-Upstream-Status; de proxy-eigen fouten hebben
//   die kop niet. Elke 5xx van de proxy en elke >= 400 van de server (POST) geeft één logregel (policy.ts failLog): alleen
//   soort, status, padsoort, Xtream-actie, https ja/nee, duur en bytes; nooit host, IP, URL of inloggegevens.
// build 95: geblokkeerd account (ban uit het beheer) -> 401 {error:"user_banned", banned:true} (ook de GET-vorm, binnen 5 min);
// elke aanvraag naar een server (ook elke doorverwijzing, probe en osfile) controleert vlak ervoor de DNS (A en AAAA; een
// DNS-fout of time-out = weigeren) en http-doelen gaan naar het gecontroleerde IP-adres met de eigen Host-header (geen DNS-rebinding).
// Security M1/M2/L8 (23-10-2026, zie policy.ts en pinned.ts):
//   - alleen de paden die de webspeler gebruikt (API's, streams, media/EPG/afbeeldingen, de eigen M3U/EPG-URL); anders 403
//     path_not_allowed. Poorten 80, 443 en >= 1024 behalve bekende interne diensten (403 port_not_allowed). Een door de proxy
//     ondertekende URL uit een afspeellijst moet media teruggeven (anders 403 content_not_allowed).
//   - optionele vast-IP-verbinding voor http en https (pinned.ts; TLS met SNI). Wegens verbindingsregressie
//     standaard fetch op hostnaam met dubbele DNS-controle; BINGR_PROXY_PIN_IP=1 schakelt vast-IP weer in.
//   - gebruik per account in de database (bingr_proxy_usage): aanvragen per uur en bytes per 24 uur, lager voor Gratis;
//     429 quota_exceeded. app_settings.proxy_limits: {enabled, free, lifetime} (enabled false = noodrem, 503 unavailable).
//   - antwoorden nooit als HTML/script (text/plain), altijd nosniff + CSP sandbox, niet-media als attachment.
import { createClient } from "jsr:@supabase/supabase-js@2";
import { b64url, isHlsPlaylist, rewritePlaylist, unb64url } from "./hls.ts";
import { ipLiteral, isBlockedIP } from "./ip.ts";
import { type Allow, allowFromSources, failLog, hostAllowed, mediaLike, overQuota, pathAllowed, portAllowed, quotaSettings, type QuotaSettings, safeContentType, safetyHeaders, upstreamStatus } from "./policy.ts";
import { PinnedError, pinnedFetch } from "./pinned.ts";
import { capStream } from "./stream.ts";
import { BANNED_BODY, bannedUntilActive, isBanError } from "../_shared/ban.ts";
import { activationRequiredFor } from "../_shared/access.ts";
import { type AllSettings, loadSettings } from "../_shared/lifetime_store.ts";
import { ACTIVATION_REQUIRED } from "../_shared/lifetime.ts";
import { OS_HOSTS, OS_PATHS, osFetch } from "./os_redirect.ts";
import { featureLocked } from "../_shared/plans.ts";

const admin = createClient(Deno.env.get("SUPABASE_URL")!, Deno.env.get("SUPABASE_SERVICE_ROLE_KEY")!, {
  auth: { autoRefreshToken: false, persistSession: false },
});
const SELF_URL = (Deno.env.get("SUPABASE_URL") ?? "").replace(/\/+$/, "") + "/functions/v1/web-proxy";

const MAX_BYTES = 200 * 1024 * 1024;
const MAX_PLAYLIST = 4 * 1024 * 1024;
const TIMEOUT_MS = 120 * 1000;
const RATE_PER_MIN = 600; // per account; ruim genoeg voor HLS (segmenten + afspeellijsten) op een paar schermen
const MAX_REDIRECTS = 5;
const TOKEN_TTL_S = 6 * 3600;
// GET met een open bereik (bytes=N-) voor een bestand: in stukken van 8 MB, zodat één aanvraag binnen de tijdslimiet
// blijft; de browser vraagt zelf het volgende stuk (206 met Content-Range).
const GET_CHUNK = 8 * 1024 * 1024;
// negeert de server Range, dan slaat de proxy zelf hooguit zoveel over om bij het gevraagde stuk te komen
const MAX_SKIP = 512 * 1024 * 1024;
// zelfde user-agent als de apps (Secrets.userAgent / Http.USER_AGENT): sommige panels laten alleen bekende spelers toe
const USER_AGENT = "Bingr v1.0.0";
const PROBE_BYTES = 64 * 1024;

// ---- OpenSubtitles (build 91) ----
// build 235: OS_HOSTS, OS_PATHS en het volgen van doorverwijzingen staan in os_redirect.ts (redirect "manual", opnieuw gecontroleerd)
const OS_PER_MIN = 40;
// build 95: tellers per account per minuut in het geheugen (begrensd), in plaats van een databaseschrijfactie per
// HLS-segment (bingr_rate_hit). Geldt per instantie van de functie; zelfde grenzen als voorheen.
type Hits = Map<string, { n: number; until: number }>;
const MAX_COUNTERS = 10_000;
function minuteLimited(map: Hits, key: string, max: number) {
  const now = Date.now(), h = map.get(key);
  if (h && h.until >= now) return ++h.n > max;
  if (map.size >= MAX_COUNTERS) {
    for (const [k, v] of map) if (v.until < now) map.delete(k);
    if (map.size >= MAX_COUNTERS) map.clear();
  }
  map.set(key, { n: 1, until: now + 60_000 });
  return false;
}
const osHits: Hits = new Map();
const osLimited = (user: string) => minuteLimited(osHits, user, OS_PER_MIN);
const proxyHits: Hits = new Map();
const proxyLimited = (user: string) => minuteLimited(proxyHits, user, RATE_PER_MIN);
async function osApi(req: Request, b: Record<string, unknown>) {
  const json = jsonFor(req);
  const key = Deno.env.get("BINGR_OPENSUBTITLES_API_KEY") ?? "";
  if (!key) return json({ error: "unavailable" }, 503);
  const host = String(b.host || "api.opensubtitles.com").replace(/^https?:\/\//, "").replace(/\/+$/, "").toLowerCase();
  const path = String(b.path ?? "");
  const method = String(b.method || "GET").toUpperCase();
  if (!OS_HOSTS.has(host) || !OS_PATHS.test(path)) return json({ error: "host_not_allowed" }, 403);
  if (method !== "GET" && method !== "POST" && method !== "DELETE") return json({ error: "method_not_allowed" }, 405);
  const u = new URL("https://" + host + "/api/v1" + path);
  const q = b.query && typeof b.query === "object" ? b.query as Record<string, unknown> : {};
  for (const k of Object.keys(q).sort()) if (q[k] != null && q[k] !== "") u.searchParams.set(k, String(q[k]));
  const headers: Record<string, string> = { "Api-Key": key, "User-Agent": USER_AGENT, "Accept": "application/json" };
  const tok = typeof b.token === "string" ? b.token : "";
  if (tok) headers["Authorization"] = "Bearer " + tok;
  let payload: string | undefined;
  if (method === "POST" && b.body != null) { headers["Content-Type"] = "application/json"; payload = JSON.stringify(b.body); }
  const ctl = new AbortController(), timer = setTimeout(() => ctl.abort(), 20_000);
  try {
    const got = await osFetch(fetch, u, { method, headers, body: payload, signal: ctl.signal });
    if ("error" in got) return json({ error: got.error }, 502);
    const r = got.res;
    const text = await r.text();
    return new Response(text.slice(0, 2 * 1024 * 1024), { status: r.status,
      headers: { ...corsFor(req), "Content-Type": r.headers.get("content-type") ?? "application/json", "Cache-Control": "no-store" } });
  } catch { return json({ error: "upstream_failed" }, 502); }
  finally { clearTimeout(timer); }
}
const osHost = (u: URL) => u.protocol === "https:" && /(^|\.)opensubtitles\.(org|com)$/i.test(u.hostname);
async function osFile(req: Request, raw: string) {
  const json = jsonFor(req);
  const t = parseTarget(raw);
  if (!t || !osHost(t)) return json({ error: "host_not_allowed" }, 403);
  const ctl = new AbortController(), timer = setTimeout(() => ctl.abort(), 20_000);
  try {
    // build 95: doorverwijzingen zelf volgen (max. 5), elke stap alleen naar opensubtitles.org/.com over https en met
    // een verse DNS-controle (guardedFetch), zodat een doorverwijzing nooit bij een intern adres uitkomt
    let url = t, r: Response | null = null;
    for (let hop = 0; hop <= MAX_REDIRECTS; hop++) {
      const got = await guardedFetch(url, { "User-Agent": USER_AGENT }, ctl.signal);
      if ("error" in got) return json({ error: got.error }, got.status);
      r = got;
      const loc = r.headers.get("location");
      if (r.status < 300 || r.status >= 400 || !loc) break;
      await r.body?.cancel();
      const next = new URL(loc, url);
      if (!osHost(next) || next.username || next.password) return json({ error: "host_not_allowed" }, 403);
      url = next; r = null;
    }
    if (!r) return json({ error: "upstream_failed" }, 502);
    const buf = new Uint8Array(await r.arrayBuffer());
    if (buf.length > 5 * 1024 * 1024) return json({ error: "too_large" }, 413);
    return new Response(buf, { status: r.status,
      headers: { ...corsFor(req), "Content-Type": r.headers.get("content-type") ?? "application/octet-stream", "Cache-Control": "no-store" } });
  } catch { return json({ error: "upstream_failed" }, 502); }
  finally { clearTimeout(timer); }
}

// build 102: de GET-vorm (?u=&t=) is open voor elke origin (Access-Control-Allow-Origin: *): het token in de URL is
// de sleutel (geen cookies of andere inloggegevens), en een Chromecast-ontvanger (eigen origin, haalt HLS met MSE op)
// heeft CORS nodig op afspeellijsten en segmenten. Ook de preflight (OPTIONS) voor een GET met Range-header.
// POST (token, os, probe, …) blijft beperkt tot bingr.online en localhost. Het token (6 uur) is ruim genoeg om te casten.
function isOpenGet(req: Request) {
  if (req.method === "GET") return true;
  return req.method === "OPTIONS" && (req.headers.get("Access-Control-Request-Method") ?? "").toUpperCase() === "GET";
}
const OPEN_GET_CORS: Record<string, string> = {
  "Access-Control-Allow-Origin": "*",
  "Access-Control-Allow-Headers": "range",
  "Access-Control-Allow-Methods": "GET, OPTIONS",
  "Access-Control-Expose-Headers": "content-type, content-length, content-range, accept-ranges, x-upstream-status, x-upstream-range",
  "Access-Control-Max-Age": "86400",
};

function corsFor(req: Request): Record<string, string> {
  if (isOpenGet(req)) return { ...OPEN_GET_CORS }; // build 102
  const origin = req.headers.get("Origin") ?? "";
  const ok = /^https:\/\/(www\.)?bingr\.online$/.test(origin) || /^http:\/\/(localhost|127\.0\.0\.1)(:\d+)?$/.test(origin);
  return {
    ...(ok ? { "Access-Control-Allow-Origin": origin } : {}),
    "Access-Control-Allow-Headers": "authorization, x-client-info, apikey, content-type, range",
    "Access-Control-Allow-Methods": "GET, POST, OPTIONS",
    "Access-Control-Expose-Headers": "content-type, content-length, content-range, accept-ranges, x-final-url, x-upstream-status, x-upstream-range, x-redirect-hosts",
    "Access-Control-Max-Age": "86400",
    "Vary": "Origin",
  };
}
const jsonFor = (req: Request) => (body: unknown, status = 200) =>
  new Response(JSON.stringify(body), { status, headers: { ...corsFor(req), "Content-Type": "application/json", "Cache-Control": "no-store" } });

// ---- inloggen (kort in het geheugen, zodat niet elk HLS-segment de auth-server raakt) ----
const authCache = new Map<string, { id: string; until: number }>();
async function sha256hex(s: string) {
  const d = new Uint8Array(await crypto.subtle.digest("SHA-256", new TextEncoder().encode(s)));
  return Array.from(d, (x) => x.toString(16).padStart(2, "0")).join("");
}
function jwtExp(token: string): number {
  try {
    const part = token.split(".")[1].replace(/-/g, "+").replace(/_/g, "/");
    const c = JSON.parse(atob(part + "===".slice((part.length + 3) % 4)));
    return typeof c.exp === "number" ? c.exp * 1000 : 0;
  } catch { return 0; }
}
// build 95: geblokkeerd account (banned_until in de toekomst, of de auth-server zegt user_banned) -> 401 BANNED_BODY.
// Alleen een niet-geblokkeerd account komt in de cache (max. 5 min), dus een nieuwe blokkade werkt binnen 5 minuten.
async function userFor(req: Request): Promise<string | Response> {
  const json = jsonFor(req);
  const token = (req.headers.get("Authorization") ?? "").replace(/^Bearer\s+/i, "");
  if (!token || token.split(".").length !== 3) return json({ error: "not_signed_in" }, 401);
  const exp = jwtExp(token);
  if (exp && exp < Date.now()) return json({ error: "not_signed_in" }, 401);
  const key = await sha256hex(token);
  const hit = authCache.get(key);
  if (hit && hit.until > Date.now()) return hit.id;
  const { data, error } = await admin.auth.getUser(token);
  if (!error && data?.user) {
    const until = Math.min(Date.now() + BAN_TTL_MS, exp || Infinity);
    if (bannedUntilActive((data.user as { banned_until?: string }).banned_until)) {
      rememberBan(data.user.id, true, until);
      return json(BANNED_BODY, 401);
    }
    if (authCache.size > 5000) authCache.clear();
    authCache.set(key, { id: data.user.id, until });
    return data.user.id;
  }
  if (isBanError(error)) return json(BANNED_BODY, 401);
  const status = (error as { status?: number } | null)?.status ?? 0;
  return status >= 400 && status < 500 ? json({ error: "not_signed_in" }, 401) : json({ error: "unavailable" }, 503);
}

// build 95: blokkade voor de GET-vorm (token van 6 uur, zonder access token): opzoeken per account, max. 5 min in het
// geheugen. Verwijderd account -> "gone" (token ongeldig). Auth-server onbereikbaar -> niet tegenhouden (30 s), zodat een
// storing het afspelen niet stopt.
const BAN_TTL_MS = 5 * 60_000;
const banCache = new Map<string, { state: "ok" | "banned" | "gone"; until: number }>();
// alleen "geblokkeerd" overnemen uit userFor; "in orde" zoekt de GET-vorm zelf op
function rememberBan(id: string, banned: boolean, until = Date.now() + BAN_TTL_MS) {
  if (banCache.size > 5000) banCache.clear();
  banCache.set(id, { state: banned ? "banned" : "ok", until: Math.min(until, Date.now() + BAN_TTL_MS) });
}
async function banState(userId: string): Promise<"ok" | "banned" | "gone"> {
  const hit = banCache.get(userId);
  if (hit && hit.until > Date.now()) return hit.state;
  let state: "ok" | "banned" | "gone" = "ok", ttl = BAN_TTL_MS;
  try {
    const { data, error } = await admin.auth.admin.getUserById(userId);
    if (!error && data?.user) state = bannedUntilActive((data.user as { banned_until?: string }).banned_until) ? "banned" : "ok";
    else if (isBanError(error)) state = "banned";
    else {
      const status = (error as { status?: number } | null)?.status ?? 0;
      if (status === 404) state = "gone";
      else ttl = 30_000; // storing: niet tegenhouden, straks opnieuw kijken
    }
  } catch { ttl = 30_000; }
  if (banCache.size > 5000) banCache.clear();
  banCache.set(userId, { state, until: Date.now() + ttl });
  return state;
}

// ---- sleutels: afgeleid van BINGR_SOURCES_KEY (staat alleen op de server) ----
function rawSourcesKey(): Uint8Array {
  const raw = Uint8Array.from(atob(Deno.env.get("BINGR_SOURCES_KEY") ?? ""), (c) => c.charCodeAt(0));
  if (raw.length !== 32) throw new Error("sources_key_missing");
  return raw;
}
let keyPromise: Promise<CryptoKey> | null = null;
function sourcesKey(): Promise<CryptoKey> {
  if (!keyPromise) {
    keyPromise = (async () => crypto.subtle.importKey("raw", rawSourcesKey(), "AES-GCM", false, ["decrypt"]))();
    keyPromise.catch(() => { keyPromise = null; });
  }
  return keyPromise;
}
// aparte HMAC-sleutel voor tokens en handtekeningen: HMAC(BINGR_SOURCES_KEY, label), nooit de AES-sleutel zelf
let macPromise: Promise<CryptoKey> | null = null;
function macKey(): Promise<CryptoKey> {
  if (!macPromise) {
    macPromise = (async () => {
      const base = await crypto.subtle.importKey("raw", rawSourcesKey(), { name: "HMAC", hash: "SHA-256" }, false, ["sign"]);
      const sub = new Uint8Array(await crypto.subtle.sign("HMAC", base, new TextEncoder().encode("bingr-web-proxy-mac-v1")));
      return crypto.subtle.importKey("raw", sub, { name: "HMAC", hash: "SHA-256" }, false, ["sign"]);
    })();
    macPromise.catch(() => { macPromise = null; });
  }
  return macPromise;
}
async function mac(msg: string, len = 32): Promise<string> {
  const sig = new Uint8Array(await crypto.subtle.sign("HMAC", await macKey(), new TextEncoder().encode(msg)));
  return b64url(sig.subarray(0, len));
}
function safeEqual(a: string, b: string) {
  if (a.length !== b.length) return false;
  let d = 0;
  for (let i = 0; i < a.length; i++) d |= a.charCodeAt(i) ^ b.charCodeAt(i);
  return d === 0;
}
/** token = <user-id>.<verloopt (unix s)>.<HMAC> */
async function makeToken(userId: string) {
  const exp = Math.floor(Date.now() / 1000) + TOKEN_TTL_S;
  return { token: `${userId}.${exp}.${await mac(`t:${userId}.${exp}`)}`, expires_at: new Date(exp * 1000).toISOString() };
}
async function tokenUser(t: string): Promise<string | null> {
  const m = /^([0-9a-f-]{36})\.(\d{9,11})\.([A-Za-z0-9_-]{43})$/i.exec(t);
  if (!m) return null;
  if (Number(m[2]) * 1000 < Date.now()) return null;
  return safeEqual(await mac(`t:${m[1]}.${m[2]}`), m[3]) ? m[1].toLowerCase() : null;
}
/** Handtekening van een URL die de proxy zelf in een afspeellijst zette (mag dan ook naar een andere host, bv. een CDN). */
const urlSig = (userId: string, url: string) => mac(`u:${userId}:${url}`, 16);

// ---- toegestane hosts: uit de eigen (versleutelde) servers van het account ----
async function open_(data: string): Promise<any> {
  const all = Uint8Array.from(atob(data), (c) => c.charCodeAt(0));
  const pt = await crypto.subtle.decrypt({ name: "AES-GCM", iv: all.subarray(0, 12) }, await sourcesKey(), all.subarray(12));
  return JSON.parse(new TextDecoder().decode(pt));
}
const allowCache = new Map<string, { allow: Allow; until: number }>();
async function allowedHosts(userId: string): Promise<Allow> {
  const hit = allowCache.get(userId);
  if (hit && hit.until > Date.now()) return hit.allow;
  const { data: row, error } = await admin.from("account_sources").select("data").eq("user_id", userId).maybeSingle();
  if (error) throw new Error(error.message);
  const allow = allowFromSources(row?.data ? (await open_(row.data))?.sources : []);
  if (allowCache.size > 5000) allowCache.clear();
  allowCache.set(userId, { allow, until: Date.now() + 60_000 });
  return allow;
}

// ---- gebruik per account (security M1/L6): in het geheugen tellen, in porties naar de database ----
let quotaCache: { at: number; v: QuotaSettings } | null = null;
async function quotaConf(): Promise<QuotaSettings> {
  if (quotaCache && Date.now() - quotaCache.at < 60_000) return quotaCache.v;
  const { data, error } = await admin.from("app_settings").select("value").eq("key", "proxy_limits").maybeSingle();
  if (error) console.error("web-proxy proxy_limits", error.message);
  const v = quotaSettings(error ? (quotaCache?.v ?? null) : data?.value);
  quotaCache = { at: Date.now(), v };
  return v;
}
// abonnement (5 min in het geheugen); een databasefout telt als Gratis (fail closed, L3)
const planCache = new Map<string, { plan: "free" | "lifetime"; until: number }>();
async function planOf(userId: string): Promise<"free" | "lifetime"> {
  const hit = planCache.get(userId);
  if (hit && hit.until > Date.now()) return hit.plan;
  const { data, error } = await admin.from("account_plans").select("plan,source,premium_until").eq("user_id", userId).maybeSingle();
  if (error) console.error("web-proxy account_plans", error.message);
  // build 193: een verlopen abonnementsspiegel of tijdelijke sandbox-Lifetime telt als Gratis
  const temporary = data?.source === "subscription" || (data?.source === "purchase" && data?.premium_until !== null && data?.premium_until !== undefined);
  const live = !temporary || (typeof data?.premium_until === "string" && Date.parse(data.premium_until) > Date.now());
  const plan = !error && data?.plan === "lifetime" && live ? "lifetime" : "free";
  if (planCache.size > 5000) planCache.clear();
  planCache.set(userId, { plan, until: Date.now() + (error ? 30_000 : 300_000) });
  return plan;
}
// build 201: een account dat (nog) een plan moet kiezen (activation_required, zelfde regel als stream_start in device-auth, platform
// web) mag de proxy niet gebruiken; ook OpenSubtitles is er alleen voor Lifetime-niveau (features.opensubtitles). Max. 5 min in het
// geheugen voor "mag" en 30 s voor "geweigerd" (een nieuw plan werkt dus snel); een storing laat het toe, zoals bij stream_start.
let settingsCache: { at: number; v: AllSettings } | null = null;
async function settingsNow(): Promise<AllSettings | null> {
  if (settingsCache && Date.now() - settingsCache.at < 60_000) return settingsCache.v;
  try { const v = await loadSettings(admin); settingsCache = { at: Date.now(), v }; return v; }
  catch (e) { console.error("web-proxy settings", e instanceof Error ? e.message.slice(0, 60) : "fout"); return settingsCache?.v ?? null; }
}
const gateCache = new Map<string, { block: boolean; until: number }>();
async function planRequired(userId: string): Promise<boolean> {
  const hit = gateCache.get(userId);
  if (hit && hit.until > Date.now()) return hit.block;
  let block = false, ttl = 30_000;
  try {
    const s = await settingsNow();
    if (s) {
      const { data } = await admin.auth.admin.getUserById(userId);
      block = await activationRequiredFor(admin, s, { id: userId, created_at: (data?.user as { created_at?: string } | undefined)?.created_at }, "web");
      ttl = block ? 30_000 : 300_000;
    }
  } catch (e) { console.error("web-proxy gate", e instanceof Error ? e.message.slice(0, 60) : "fout"); }
  if (gateCache.size > 5000) gateCache.clear();
  gateCache.set(userId, { block, until: Date.now() + ttl });
  return block;
}
const planBlock = (req: Request) => jsonFor(req)({ ...ACTIVATION_REQUIRED, premium: true }, 403);
type Usage = { req: number; bytes: number; at: number; used: { requests_hour: number; bytes_day: number } | null };
const usage = new Map<string, Usage>();
const FLUSH_REQ = 25, FLUSH_BYTES = 64 * 1024 * 1024, FLUSH_MS = 15_000;
function usageOf(user: string): Usage {
  let u = usage.get(user);
  if (!u) {
    if (usage.size > 10_000) usage.clear();
    u = { req: 0, bytes: 0, at: 0, used: null };
    usage.set(user, u);
  }
  return u;
}
async function flushUsage(user: string, u: Usage) {
  const req = u.req, bytes = u.bytes;
  u.req = 0; u.bytes = 0; u.at = Date.now();
  const { data, error } = await admin.rpc("bingr_proxy_usage", { p_user: user, p_requests: req, p_bytes: bytes });
  if (error || !data) {
    // database even weg: niet tegenhouden (de teller per minuut in het geheugen blijft), straks opnieuw schrijven
    console.error("web-proxy usage", error?.message ?? "leeg");
    u.req += req; u.bytes += bytes;
    return;
  }
  u.used = { requests_hour: Number(data.requests_hour) || 0, bytes_day: Number(data.bytes_day) || 0 };
}
/** null = mag; anders het foutantwoord (noodrem 503, limiet 429 quota_exceeded). */
async function quotaBlock(req: Request, user: string): Promise<Response | null> {
  const json = jsonFor(req);
  const conf = await quotaConf();
  if (!conf.enabled) return json({ error: "unavailable" }, 503);
  const u = usageOf(user);
  u.req++;
  if (!u.used || u.req >= FLUSH_REQ || u.bytes >= FLUSH_BYTES || Date.now() - u.at > FLUSH_MS) await flushUsage(user, u);
  const q = conf[await planOf(user)];
  if (u.used && overQuota({ requests_hour: u.used.requests_hour + u.req, bytes_day: u.used.bytes_day + u.bytes }, q)) {
    return json({ error: "quota_exceeded" }, 429);
  }
  return null;
}
const countBytes = (user: string, n: number) => { usageOf(user).bytes += n; };

// nooit naar interne adressen, ook niet via een doorverwijzing. build 95: IP-controle in ip.ts (isBlockedIP, getest).
function privateHost(host: string) {
  const h = host.toLowerCase().replace(/\.$/, "");
  if (h === "localhost" || h.endsWith(".localhost") || h.endsWith(".local") || h.endsWith(".internal")) return true;
  if (h.startsWith("[") || h.includes(":")) return true; // IPv6-literals niet nodig voor IPTV-servers
  const lit = ipLiteral(h); // new URL() maakt van 2130706433 / 0x7f.1 / 017700000001 al 127.0.0.1; de rest weigeren
  if (lit) return "bad" in lit || isBlockedIP(lit.ip);
  return false;
}

// build 95: DNS vlak voor elke aanvraag. A én AAAA; elk adres moet publiek zijn. Een DNS-fout of time-out (anders dan
// "geen records van dit type") = weigeren; geen enkel adres = weigeren. Vroeger telde een fout als "in orde".
type Blocked = { error: string; status: number };
type Lookup = { addrs: string[] } | Blocked;
const DNS_TIMEOUT_MS = 2500;
let dnsMissingLogged = false;
/** build 95: voor ping/statuscontrole: kan deze runtime DNS opvragen en IP's vastzetten? */
export function proxyCaps() { return { dns: typeof Deno.resolveDns === "function", pin: pinOn() }; }
// alleen goedgekeurde adressen, kort (60 s): de verbinding gaat naar precies een van deze adressen (pinned.ts)
const dnsCache = new Map<string, { addrs: string[]; until: number }>();
async function resolveOne(host: string, type: "A" | "AAAA"): Promise<string[] | null> {
  const ctl = new AbortController();
  const timer = setTimeout(() => ctl.abort(), DNS_TIMEOUT_MS);
  try {
    return await Deno.resolveDns(host, type, { signal: ctl.signal });
  } catch (e) {
    // NotFound = deze naam heeft geen records van dit type (bv. geen AAAA): gewoon leeg
    if (!ctl.signal.aborted && e instanceof Deno.errors.NotFound) return [];
    return null; // time-out of andere DNS-fout
  } finally { clearTimeout(timer); }
}
async function lookup(hostIn: string, useCache: boolean): Promise<Lookup> {
  const host = hostIn.toLowerCase().replace(/\.$/, "");
  if (privateHost(host)) return { error: "host_not_allowed", status: 403 };
  const lit = ipLiteral(host);
  if (lit && "ip" in lit) return { addrs: [lit.ip] }; // publiek IP-literal (privateHost keurde het al)
  if (useCache) {
    const hit = dnsCache.get(host);
    if (hit && hit.until > Date.now()) return { addrs: hit.addrs };
  }
  if (typeof Deno.resolveDns !== "function") {
    // build 95: deze runtime kan geen DNS opvragen: niet alles weigeren (dan speelt de webspeler niets meer af);
    // interne namen en IP-adressen zijn hierboven al geweigerd. Leeg = niet vastzetten, op hostnaam ophalen.
    if (!dnsMissingLogged) { dnsMissingLogged = true; console.error("web-proxy: geen Deno.resolveDns; alleen hostnaam/IP-controle"); }
    return { addrs: [] };
  }
  const [a, aaaa] = await Promise.all([resolveOne(host, "A"), resolveOne(host, "AAAA")]);
  // een fout bij één van beide (bv. een kapotte AAAA-server) mag; beide fout = weigeren
  // spoedfix 25-10: eigen code (dns_failed) in plaats van upstream_failed, zodat de webspeler het juiste zegt
  if (a == null && aaaa == null) return { error: "dns_failed", status: 502 };
  const addrs = [...(a ?? []), ...(aaaa ?? [])];
  if (!addrs.length) return { error: "dns_failed", status: 502 };
  if (addrs.some(isBlockedIP)) return { error: "host_not_allowed", status: 403 };
  if (dnsCache.size > 5000) dnsCache.clear();
  dnsCache.set(host, { addrs, until: Date.now() + 60_000 });
  return { addrs };
}

// Herstel 27-10-2026: na de pin-wijziging van 23-10 weigeren sommige IPTV-servers de ruwe TCP-verbinding.
// Standaard daarom weer fetch op hostnaam, met de bestaande host-/pad-/poort- en dubbele DNS-controle.
// Vast-IP-transport blijft opt-in via BINGR_PROXY_PIN_IP=1, voor een later gecontroleerd herstel.
const pinOn = () => Deno.env.get("BINGR_PROXY_PIN_IP") === "1" && typeof Deno.connect === "function" && typeof Deno.startTls === "function";

/**
 * Eén aanvraag (GET, geen automatische doorverwijzing) met DNS-controle; alleen bij expliciete opt-in naar een vast IP.
 */
async function guardedFetch(url: URL, headers: Record<string, string>, signal: AbortSignal): Promise<Response | Blocked> {
  if (!portAllowed(url)) return { error: "port_not_allowed", status: 403 };
  const host = url.hostname;
  const r = await lookup(host, true);
  if ("error" in r) return r;
  if (pinOn() && r.addrs.length) {
    // IPv4 eerst; lukt verbinden niet, dan het volgende gecontroleerde adres (max. 3)
    const order = [...r.addrs.filter((x) => !x.includes(":")), ...r.addrs.filter((x) => x.includes(":"))].slice(0, 3);
    let last: unknown = null;
    for (const ip of order) {
      try { return await pinnedFetch(url, { ip, headers, signal }); }
      catch (e) { last = e; if (signal.aborted) throw e; }
    }
    throw last ?? new Error("connect_failed");
  }
  // Standaardroute: vlak voor fetch nogmaals DNS controleren; ieder geretourneerd IP moet publiek zijn
  const again = await lookup(host, false);
  if ("error" in again) return again;
  return await fetch(url, { method: "GET", headers, redirect: "manual", signal });
}

type Upstream = { res: Response; url: URL; hosts: string[] } | { error: string; status: number };

/**
 * Haalt `target` op en volgt doorverwijzingen zelf (max. 5; http of https, elke publieke host, nooit intern). Geeft
 * het eindadres na een doorverwijzing 401/403/404/410/5xx, dan één keer de hele keten opnieuw: Xtream-panels
 * verwijzen door naar een load balancer met een token dat aan het IP-adres van de eerste aanvraag vastzit.
 */
async function upstream(target: URL, range: string | null, ctl: AbortController): Promise<Upstream> {
  for (let attempt = 0; attempt < 2; attempt++) {
    let res: Response | null = null;
    let url = target;
    const hosts: string[] = [];
    try {
      for (let hop = 0; hop <= MAX_REDIRECTS; hop++) {
        const headers: Record<string, string> = { "User-Agent": USER_AGENT, "Accept": "*/*", "Accept-Encoding": "identity" };
        if (range) headers["Range"] = range;
        const got = await guardedFetch(url, headers, ctl.signal);
        if ("error" in got) return got;
        res = got;
        if (res.status < 300 || res.status >= 400 || !res.headers.get("location")) break;
        await res.body?.cancel();
        const next = new URL(res.headers.get("location")!, url);
        const host = next.hostname.toLowerCase();
        if (next.protocol !== "https:" && next.protocol !== "http:") return { error: "bad_url", status: 400 };
        if (next.username || next.password) return { error: "bad_url", status: 400 };
        if (privateHost(host)) return { error: "host_not_allowed", status: 403 }; // DNS: guardedFetch bij de volgende stap
        url = next;
        hosts.push(host + (next.port ? ":" + next.port : ""));
        res = null;
      }
    } catch (e) {
      if (ctl.signal.aborted) return { error: "timeout", status: 504 };
      // spoedfix 25-10: welke stap mislukte (verbinden, TLS, antwoord); nooit host of IP
      const kind = e instanceof PinnedError ? e.kind : "upstream_failed";
      return { error: kind, status: upstreamStatus(kind) };
    }
    if (!res) return { error: "upstream_failed", status: 502 };
    const retry = attempt === 0 && hosts.length > 0 && [401, 403, 404, 410, 500, 502, 503, 509].includes(res.status);
    if (!retry) return { res, url, hosts };
    await res.body?.cancel();
    await new Promise((r) => setTimeout(r, 400));
  }
  return { error: "upstream_failed", status: 502 };
}

/** Diagnose (POST {action:"probe", url}): eerste 64 KB en wat de server antwoordt, als JSON. */
async function probe(req: Request, target: URL, user: string) {
  const json = jsonFor(req);
  if (proxyLimited(user)) return json({ error: "rate_limited" }, 429);
  const host = target.hostname.toLowerCase();
  // DNS-controle volgt in guardedFetch, vlak voor elke aanvraag
  const allow = await allowedHosts(user);
  if (privateHost(host) || !hostAllowed(host, allow)) return json({ error: "host_not_allowed" }, 403);
  if (!portAllowed(target)) return json({ error: "port_not_allowed" }, 403);
  if (!pathAllowed(target, allow, false).ok) return json({ error: "path_not_allowed" }, 403);
  const qb = await quotaBlock(req, user);
  if (qb) return qb;
  const ctl = new AbortController();
  const timer = setTimeout(() => ctl.abort(), 20_000);
  // de webspeler geeft het na een paar seconden op (HLS-controle): dan ook de aanvraag naar de server stoppen
  try { req.signal?.addEventListener("abort", () => ctl.abort()); } catch { /* geen signal in deze runtime */ }
  const t0 = Date.now();
  const up = await upstream(target, `bytes=0-${PROBE_BYTES - 1}`, ctl);
  if ("error" in up) {
    clearTimeout(timer);
    console.warn(failLog({ error: up.error, target, ms: Date.now() - t0, form: "probe" }));
    // build 95: intern adres (na DNS, ook via een doorverwijzing) blijft een 403, zoals vóór de DNS-controle in guardedFetch
    if (up.error === "host_not_allowed" || up.error === "port_not_allowed") return json({ error: up.error }, 403);
    return json({ probe: true, error: up.error, ms: Date.now() - t0 });
  }
  const { res, url, hosts } = up;
  const parts: Uint8Array[] = [];
  let n = 0;
  try {
    const reader = res.body?.getReader();
    while (reader && n < PROBE_BYTES) {
      const { done, value } = await reader.read();
      if (done) break;
      parts.push(value); n += value.byteLength;
    }
    await reader?.cancel();
  } catch { /* afgebroken: wat er is */ }
  clearTimeout(timer);
  countBytes(user, n);
  const all = new Uint8Array(Math.min(n, PROBE_BYTES));
  let o = 0;
  for (const p of parts) { const take = Math.min(p.byteLength, all.length - o); all.set(p.subarray(0, take), o); o += take; if (o >= all.length) break; }
  let bin = "";
  for (let i = 0; i < all.length; i += 0x8000) bin += String.fromCharCode(...all.subarray(i, i + 0x8000));
  const cr = res.headers.get("content-range") ?? "";
  const total = /\/(\d+)$/.exec(cr)?.[1] ?? (res.status === 200 ? res.headers.get("content-length") : null);
  return json({
    probe: true, status: res.status, contentType: res.headers.get("content-type") ?? "", size: total ? Number(total) : null,
    rangeHonored: res.status === 206, acceptRanges: res.headers.get("accept-ranges") ?? "", redirects: hosts,
    finalProtocol: url.protocol.replace(":", ""), ms: Date.now() - t0, head: btoa(bin),
  });
}

async function proxy(req: Request, opts: { target: URL; range: string | null; user: string; trusted: boolean; get: boolean; token?: string; openRange?: boolean }) {
  const json = jsonFor(req);
  const { target, user, get } = opts;
  let range = opts.range;
  opts.openRange = !!range && /^bytes=\d+-$/.test(range);
  // build 95: teller in het geheugen in plaats van een databaseschrijfactie per HLS-segment
  if (proxyLimited(user)) return json({ error: "rate_limited" }, 429);

  const host = target.hostname.toLowerCase();
  if (privateHost(host)) return json({ error: "host_not_allowed" }, 403);
  if (!portAllowed(target)) return json({ error: "port_not_allowed" }, 403);
  if (!opts.trusted) {
    const allow = await allowedHosts(user);
    if (!hostAllowed(host, allow)) return json({ error: "host_not_allowed" }, 403);
    if (!pathAllowed(target, allow, false).ok) return json({ error: "path_not_allowed" }, 403);
  }
  const qb = await quotaBlock(req, user);
  if (qb) return qb;
  // DNS (intern adres?) controleert guardedFetch vlak voor elke aanvraag, ook bij elke doorverwijzing

  // GET-bereik voor iets dat geen afspeellijst is: begrenzen tot GET_CHUNK. Open (bytes=N-, Chrome/Firefox) én gesloten
  // bereiken die groter zijn (Safari vraagt bytes=0-<eind>): anders loopt een film van > 200 MB op too_large (413)
  const looksPlaylist = /\.m3u8?$/i.test(target.pathname);
  let rangeFrom: number | null = null;
  if (get && range && !looksPlaylist) {
    const m = /^bytes=(\d+)-(\d*)$/.exec(range);
    if (m) {
      const from = Number(m[1]);
      const to = m[2] === "" ? Infinity : Number(m[2]);
      if (to >= from) {
        rangeFrom = from;
        if (to - from + 1 > GET_CHUNK) range = `bytes=${from}-${from + GET_CHUNK - 1}`;
      }
    }
  }

  const ctl = new AbortController();
  const timer = setTimeout(() => ctl.abort(), TIMEOUT_MS);
  // de browser breekt af (doorspoelen, sluiten): ook de aanvraag naar de server stoppen, anders telt die als tweede verbinding
  try { req.signal?.addEventListener("abort", () => ctl.abort()); } catch { /* geen signal in deze runtime */ }
  const t0 = Date.now();
  const up = await upstream(target, range, ctl);
  if ("error" in up) {
    clearTimeout(timer);
    if (up.status >= 500) console.warn(failLog({ error: up.error, target, ms: Date.now() - t0, form: get ? "get" : "post" }));
    return json({ error: up.error }, up.status);
  }
  const { res, url, hosts } = up;
  // de server van de gebruiker zelf gaf een fout (wordt ongewijzigd doorgegeven, met X-Upstream-Status): wel loggen
  if (res.status >= 400 && !get) console.warn(failLog({ upstream: res.status, target, ms: Date.now() - t0, redirects: hosts.length, form: "post" }));

  const len = Number(res.headers.get("content-length") ?? "");
  const ctype = res.headers.get("content-type") ?? "";
  // security M1: een ondertekende URL uit een afspeellijst (mag naar elke publieke host) moet media teruggeven
  if (opts.trusted && res.ok && !mediaLike(ctype) && !/\.m3u8?$/i.test(url.pathname)) {
    clearTimeout(timer); await res.body?.cancel();
    return json({ error: "content_not_allowed" }, 403);
  }
  const safeType = safeContentType(ctype);
  const out = new Headers({ ...corsFor(req), ...safetyHeaders(safeType), "Cache-Control": "no-store", "X-Final-URL": url.toString(), "X-Upstream-Status": String(res.status) });
  if (hosts.length) out.set("X-Redirect-Hosts", hosts.join(","));
  if (range) out.set("X-Upstream-Range", res.status === 206 ? "yes" : "no");

  // de server negeert Range (200 met het hele bestand, komt voor bij Xtream-servers voor /movie/ en /series/):
  // zelf een 206 maken voor het gevraagde stuk (tot GET_CHUNK; vanaf een verschuiving die we kunnen overslaan),
  // zodat <video> het bestand toch in stukken kan afspelen en doorspoelen
  const plainMedia = !/mpegurl/i.test(ctype) && !/\.m3u8$/i.test(url.pathname) && !looksPlaylist;
  if (get && rangeFrom != null && res.status === 200 && res.body && plainMedia && len > 0 && Number.isFinite(len)) {
    if (rangeFrom >= len) {
      clearTimeout(timer); await res.body.cancel();
      out.set("content-range", `bytes */${len}`);
      return new Response(null, { status: 416, headers: out });
    }
    if (rangeFrom > MAX_SKIP) { clearTimeout(timer); await res.body.cancel(); return json({ error: "range_not_supported" }, 502); }
    // open bereik (bytes=N-): in één keer doorstromen (tot MAX_BYTES); elk volgend stuk zou de server weer vanaf het
    // begin laten sturen. Breekt het af (tijdslimiet), dan vraagt de browser zelf verder vanaf waar hij was.
    const want = Math.min(opts.openRange ? MAX_BYTES : GET_CHUNK, len - rangeFrom);
    const from = rangeFrom;
    let skip = from, sent = 0;
    const slice = new TransformStream<Uint8Array, Uint8Array>({
      transform(chunk, c) {
        let part = chunk;
        if (skip > 0) {
          if (part.byteLength <= skip) { skip -= part.byteLength; return; }
          part = part.subarray(skip); skip = 0;
        }
        if (sent + part.byteLength > want) part = part.subarray(0, want - sent);
        if (part.byteLength) { c.enqueue(part); sent += part.byteLength; countBytes(user, part.byteLength); }
        if (sent >= want) { clearTimeout(timer); c.terminate(); }
      },
      flush() { clearTimeout(timer); },
    });
    out.set("content-type", safeType);
    out.set("content-length", String(want));
    out.set("content-range", `bytes ${from}-${from + want - 1}/${len}`);
    out.set("accept-ranges", "bytes");
    return new Response(res.body.pipeThrough(slice), { status: 206, headers: out });
  }

  if (len > MAX_BYTES) { clearTimeout(timer); await res.body?.cancel(); return json({ error: "too_large" }, 413); }
  if (get && res.status === 200 && /^image\//i.test(ctype)) out.set("Cache-Control", "private, max-age=86400");

  // GET-vorm + HLS-afspeellijst: herschrijven, zodat de browser alles via de proxy ophaalt
  const maybePlaylist = /mpegurl/i.test(ctype) || /\.m3u8$/i.test(url.pathname) || looksPlaylist;
  if (get && res.ok && res.status !== 206 && maybePlaylist && !(len > MAX_PLAYLIST) && res.body) {
    let text: string;
    try {
      const reader = res.body.getReader();
      const parts: Uint8Array[] = [];
      let n = 0;
      for (;;) {
        const { done, value } = await reader.read();
        if (done) break;
        n += value.byteLength;
        if (n > MAX_PLAYLIST) { await reader.cancel(); clearTimeout(timer); return json({ error: "too_large" }, 413); }
        parts.push(value);
      }
      const all = new Uint8Array(n);
      let o = 0;
      for (const p of parts) { all.set(p, o); o += p.byteLength; }
      text = new TextDecoder().decode(all);
    } catch {
      clearTimeout(timer);
      return ctl.signal.aborted ? json({ error: "timeout" }, 504) : json({ error: "upstream_failed" }, 502);
    }
    clearTimeout(timer);
    if (isHlsPlaylist(text)) {
      const sigs = new Map<string, string>();
      const urls: string[] = [];
      rewritePlaylist(text, url.toString(), (abs) => { urls.push(abs); return abs; });
      await Promise.all(urls.map(async (u) => { if (!sigs.has(u)) sigs.set(u, await urlSig(user, u)); }));
      const t = encodeURIComponent(opts.token ?? "");
      text = rewritePlaylist(text, url.toString(), (abs) => `${SELF_URL}?u=${b64url(abs)}&t=${t}&s=${sigs.get(abs)}`);
      out.set("content-type", "application/vnd.apple.mpegurl");
      for (const [k, v] of Object.entries(safetyHeaders("application/vnd.apple.mpegurl"))) out.set(k, v);
      out.delete("Content-Disposition");
    } else out.set("content-type", safeType);
    countBytes(user, n0(text));
    return new Response(text, { status: res.status, headers: out });
  }

  // komt er toch gecomprimeerd iets binnen, dan pakt fetch het uit en klopt de lengte niet meer: dan zonder lengte
  const encoded = /^(gzip|br|deflate|zstd)/i.test(res.headers.get("content-encoding") ?? "");
  for (const h of ["content-length", "content-range", "accept-ranges", "last-modified", "etag"]) {
    const v = res.headers.get(h);
    if (v && !(encoded && h === "content-length")) out.set(h, v);
  }
  out.set("content-type", safeType);
  if (!res.body) { clearTimeout(timer); return new Response(null, { status: res.status, headers: out }); }

  // doorstromen zonder te bufferen (stream.ts); boven 200 MB of na 120 s afbreken
  const cap = capStream(MAX_BYTES, (n) => countBytes(user, n), () => {
    console.warn(failLog({ error: "too_large", target, ms: Date.now() - t0, bytes: MAX_BYTES, form: get ? "get" : "post" }));
    ctl.abort();
  }, () => clearTimeout(timer));
  return new Response(res.body.pipeThrough(cap), { status: res.status, headers: out });
}

const n0 = (t: string) => t.length;

function parseTarget(raw: string): URL | null {
  let u: URL;
  try { u = new URL(raw); } catch { return null; }
  if (u.protocol !== "https:" && u.protocol !== "http:") return null;
  if (u.username || u.password) return null;
  return u;
}

Deno.serve(async (req) => {
  const json = jsonFor(req);
  if (req.method === "OPTIONS") return new Response("ok", { headers: corsFor(req) });
  try {
    if (req.method === "GET") {
      const q = new URL(req.url).searchParams;
      let raw = "";
      try { raw = unb64url(q.get("u") ?? ""); } catch { return json({ error: "bad_url" }, 400); }
      const target = parseTarget(raw);
      if (!target) return json({ error: "bad_url" }, 400);
      const t = q.get("t") ?? "";
      const user = await tokenUser(t);
      if (!user) return json({ error: "bad_token" }, 401);
      // build 95: geblokkeerd of verwijderd account: het token (6 uur) werkt niet meer (opgezocht, max. 5 min in het geheugen)
      const bs = await banState(user);
      if (bs === "banned") return json(BANNED_BODY, 401);
      if (bs === "gone") return json({ error: "bad_token" }, 401);
      if (await planRequired(user)) return planBlock(req);
      const range = req.headers.get("Range");
      if (range && !/^bytes=\d*-\d*(,\s*\d*-\d*)*$/.test(range)) return json({ error: "bad_range" }, 400);
      const s = q.get("s") ?? "";
      const trusted = !!s && safeEqual(await urlSig(user, target.toString()), s);
      return await proxy(req, { target, range, user, trusted, get: true, token: t });
    }
    if (req.method !== "POST") return json({ error: "method_not_allowed" }, 405);

    let body: Record<string, unknown>;
    try {
      const text = await req.text();
      if (text.length > 8192) return json({ error: "bad_json" }, 400);
      body = JSON.parse(text);
      if (!body || typeof body !== "object" || Array.isArray(body)) throw new Error();
    } catch { return json({ error: "bad_json" }, 400); }

    if (body.action === "ping") return json({ ok: true, ...proxyCaps() }); // statuspagina: werkt de proxy (zonder inloggen)

    if (body.action === "token") {
      const user = await userFor(req);
      if (user instanceof Response) return user;
      if (await planRequired(user)) return planBlock(req);
      return json(await makeToken(user));
    }

    if (body.action === "os" || body.action === "osfile") {
      const ou = await userFor(req);
      if (ou instanceof Response) return ou;
      if (await planRequired(ou)) return planBlock(req);
      // build 201: OpenSubtitles (met de serversleutel van Bingr) alleen voor Lifetime-niveau, zoals features.opensubtitles
      if (await planOf(ou) !== "lifetime") return json(featureLocked("opensubtitles", "free"), 403);
      if (osLimited(ou)) return json({ error: "rate_limited" }, 429);
      return body.action === "os" ? await osApi(req, body) : await osFile(req, String(body.url ?? ""));
    }

    const target = parseTarget(String(body.url ?? ""));
    if (!target) return json({ error: "bad_url" }, 400);
    if (body.action === "probe") {
      const pu = await userFor(req);
      if (pu instanceof Response) return pu;
      if (await planRequired(pu)) return planBlock(req);
      return await probe(req, target, pu);
    }
    const range = body.range == null || body.range === "" ? null : String(body.range);
    if (range && !/^bytes=\d*-\d*(,\s*\d*-\d*)*$/.test(range)) return json({ error: "bad_range" }, 400);

    const user = await userFor(req);
    if (user instanceof Response) return user;
    if (await planRequired(user)) return planBlock(req);
    return await proxy(req, { target, range, user, trusted: false, get: false });
  } catch (e) {
    console.error("web-proxy", e instanceof Error ? e.message : e);
    return json({ error: "server_error" }, 500);
  }
});

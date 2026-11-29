// Bingr introdb (build 179): tijden van intro, samenvatting en aftiteling per aflevering (TheIntroDB, openbaar, geen sleutel).
// Contract: docs/ACCOUNT.md → "Build 179", punt 10.
//   POST { tmdb, imdb?, season, episode } (met apikey + Authorization: Bearer <access_token>)
//   200 { ok: true, intro: {start,end}|null, recap: {start,end}|null, credits: {start}|null, cached }
//   200 { ok: false, error: "not_found" | "unavailable" } · 400 bad_request · 401 not_signed_in · 405 · 429 rate_limited
// Cache: tabel ratings_cache (sleutel introdb:<tmdb>:<seizoen>:<aflevering>), gevonden 30 dagen, niet gevonden 1 dag.
// Build 198: tweede bron introdb.app (function-secret INTRODB_APP_API, optioneel, alleen als X-API-Key) voor wat TheIntroDB mist.
// Build 186: zonder tmdb ook POST { title, year?, imdb?, season, episode }: de server zoekt het TMDB-id van de serie
// (function-secret BINGR_TMDB_API_KEY, nooit in een antwoord of log) en bewaart het in ratings_cache onder
// introdb-show:<genormaliseerde titel>:<jaar> (gevonden 30 dagen, niet gevonden 1 dag).
import { createClient } from "jsr:@supabase/supabase-js@2";
import { BANNED_BODY, bannedUntilActive, isBanError } from "../_shared/ban.ts";
import { planRequiredForRequest } from "../_shared/access.ts";
import { ACTIVATION_REQUIRED } from "../_shared/lifetime.ts";
import {
  appUrl, cacheKey, externalImdb, fresh, type Lookup, mergeResults, needsSecond, parseBody, PER_MINUTE, type Result, showId, showKey,
  showQueries, tmdbAuth, toResult, toResultApp, url, type Want,
} from "./logic.ts";

const env = (k: string) => Deno.env.get(k);
const admin = createClient(env("SUPABASE_URL")!, env("SUPABASE_SERVICE_ROLE_KEY")!, {
  auth: { autoRefreshToken: false, persistSession: false },
});
const cors = {
  "Access-Control-Allow-Origin": "*",
  "Access-Control-Allow-Headers": "authorization, x-client-info, apikey, content-type",
  "Access-Control-Allow-Methods": "POST, OPTIONS",
  "Access-Control-Max-Age": "86400",
};
const json = (body: unknown, status = 200) =>
  new Response(JSON.stringify(body), { status, headers: { ...cors, "Content-Type": "application/json", "Cache-Control": "no-store" } });

async function authed(req: Request): Promise<{ id: string } | Response> {
  const token = (req.headers.get("Authorization") ?? "").replace(/^Bearer\s+/i, "");
  if (!token || token.split(".").length !== 3) return json({ error: "not_signed_in" }, 401);
  const { data, error } = await admin.auth.getUser(token);
  if (!error && data?.user) return bannedUntilActive((data.user as { banned_until?: string }).banned_until) ? json(BANNED_BODY, 401) : data.user;
  if (isBanError(error)) return json(BANNED_BODY, 401);
  const status = (error as { status?: number } | null)?.status ?? 0;
  return status >= 400 && status < 500 ? json({ error: "not_signed_in" }, 401) : json({ error: "unavailable" }, 503);
}

async function limited(user: string): Promise<boolean> {
  const { data, error } = await admin.rpc("bingr_rate_hit", { p_key: `introdb:${user}`, p_max: PER_MINUTE, p_window: 60 });
  if (error) { console.error("introdb rate_hit", error.message); return false; }
  return data === false;
}

const TMDB = "https://api.themoviedb.org/3";
const TMDB_KEY = env("BINGR_TMDB_API_KEY") ?? "";

/** TMDB-id van de serie: eerst uit de cache, anders /find (imdb), /search/tv met en zonder jaar. undefined = TMDB onbereikbaar. */
async function resolveShow(l: Lookup): Promise<number | null | undefined> {
  const key = showKey(l);
  const { data: row } = await admin.from("ratings_cache").select("body,fetched_at").eq("key", key).maybeSingle();
  const known = (row?.body as { tmdb?: number | null } | undefined)?.tmdb ?? null;
  if (row && fresh(row.fetched_at, known !== null, Date.now())) return known;
  const a = tmdbAuth(TMDB_KEY);
  if (!a.header && !a.param) return row ? known : undefined;
  let id: number | null = null;
  try {
    for (const [path, q] of showQueries(l)) {
      const u = new URL(TMDB + path);
      for (const [k, v] of Object.entries(q)) u.searchParams.set(k, v);
      if (a.param) u.searchParams.set("api_key", a.param);
      const r = await fetch(u, { headers: { Accept: "application/json", ...(a.header ? { Authorization: a.header } : {}) }, signal: AbortSignal.timeout(6000) });
      if (r.status === 404) { await r.body?.cancel(); continue; }
      if (!r.ok) { await r.body?.cancel(); throw new Error(`tmdb_${r.status}`); }
      id = showId(await r.json());
      if (id) break;
    }
  } catch (e) {
    console.error("introdb tmdb", e instanceof Error ? e.message.slice(0, 40) : "fout");
    return row ? known : undefined;
  }
  const { error } = await admin.from("ratings_cache").upsert({ key, body: { tmdb: id }, fetched_at: new Date().toISOString() });
  if (error) console.error("introdb cache", error.message);
  return id;
}

const APP_KEY = env("INTRODB_APP_API") ?? "";   // alleen als X-API-Key; nooit in een antwoord of log

/** Tweede bron: introdb.app per imdb-id van de serie (uit het verzoek, anders via TMDB external_ids). undefined = onbereikbaar. */
async function secondSource(w: Want): Promise<Result | null | undefined> {
  let imdb = w.imdb;
  if (!imdb) {
    const a = tmdbAuth(TMDB_KEY);
    if (a.header || a.param) {
      try {
        const u = new URL(`${TMDB}/tv/${w.tmdb}/external_ids`);
        if (a.param) u.searchParams.set("api_key", a.param);
        const r = await fetch(u, { headers: { Accept: "application/json", ...(a.header ? { Authorization: a.header } : {}) }, signal: AbortSignal.timeout(6000) });
        if (r.ok) imdb = externalImdb(await r.json()); else await r.body?.cancel();
      } catch (e) { console.error("introdb external_ids", e instanceof Error ? e.message.slice(0, 40) : "fout"); }
    }
  }
  const target = appUrl(imdb, w.season, w.episode);
  if (!target) return null;
  try {
    const r = await fetch(target, { headers: { Accept: "application/json", ...(APP_KEY ? { "X-API-Key": APP_KEY } : {}) }, signal: AbortSignal.timeout(6000) });
    if (r.status === 404) { await r.body?.cancel(); return null; }
    if (!r.ok) { await r.body?.cancel(); throw new Error(`introdbapp_${r.status}`); }
    return toResultApp(await r.json());
  } catch (e) {
    console.error("introdb app", e instanceof Error ? e.message.slice(0, 40) : "fout");
    return undefined;
  }
}

function answer(r: Result | null, cached: boolean): Response {
  return r ? json({ ok: true, ...r, cached }) : json({ ok: false, error: "not_found", cached });
}

Deno.serve(async (req) => {
  if (req.method === "OPTIONS") return new Response(null, { status: 204, headers: cors });
  if (req.method !== "POST") return json({ error: "method" }, 405);
  const user = await authed(req);
  if (user instanceof Response) return user;
  // build 201: een account dat nog een plan moet kiezen (activation_required) gebruikt deze dienst niet
  if (await planRequiredForRequest(admin, req, user)) return json({ ...ACTIVATION_REQUIRED, premium: true }, 403);
  const asked = parseBody(await req.json().catch(() => null));
  if (!asked) return json({ error: "bad_request" }, 400);
  if (await limited(user.id)) return json({ error: "rate_limited" }, 429);
  let want: Want;
  if (asked.tmdb === null) {
    const id = await resolveShow(asked);
    if (id === undefined) return json({ ok: false, error: "unavailable" });
    if (id === null) return answer(null, true);
    want = { tmdb: id, imdb: asked.imdb, season: asked.season, episode: asked.episode };
  } else want = asked;
  const key = cacheKey(want);
  const { data: row } = await admin.from("ratings_cache").select("body,fetched_at").eq("key", key).maybeSingle();
  const cb = row?.body as { result?: Result | null; app?: boolean } | undefined;
  const cachedResult = cb?.result ?? null;
  const isFresh = !!row && fresh(row.fetched_at, cachedResult !== null, Date.now());
  const tried = cb?.app === true;
  if (isFresh && !needsSecond(cachedResult, tried)) return answer(cachedResult, true);
  let result: Result | null = isFresh ? cachedResult : null;
  if (!isFresh) {
    try {
      const r = await fetch(url(want), { headers: { Accept: "application/json" }, signal: AbortSignal.timeout(8000) });
      if (r.status === 404) { await r.body?.cancel(); result = null; }
      else if (!r.ok) { await r.body?.cancel(); throw new Error(`introdb_${r.status}`); }
      else result = toResult(await r.json());
    } catch (e) {
      console.error("introdb upstream", e instanceof Error ? e.message.slice(0, 40) : "fout");
      if (row) return answer(cachedResult, true);
      return json({ ok: false, error: "unavailable" });
    }
  }
  // build 198: ontbreekt de intro, dan aanvullen uit introdb.app (alleen als die bron bereikbaar was, tellen we hem als geprobeerd)
  let appTried = isFresh ? tried : false;
  if (needsSecond(result, appTried)) {
    const second = await secondSource(want);
    if (second !== undefined) { result = mergeResults(result, second); appTried = true; }
  }
  const { error } = await admin.from("ratings_cache").upsert({ key, body: { result, app: appTried }, fetched_at: new Date().toISOString() });
  if (error) console.error("introdb cache", error.message);
  return answer(result, false);
});

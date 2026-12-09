// BingrTV (build 226): eigen video's van Bingr op https://bingrtv.bingr.online. Contract: build 226 (CONTRACT.md van de build).
// Openbaar (geen account; verify_jwt uit, zoals status), POST JSON met header `apikey`:
//   {action:"list"}  -> {ok:true, items:[{id, title, description, cover, poster|null, video, videoHd|null, sort}], ttl:21600}
//        alleen zichtbare items, sort oplopend, dan created_at aflopend. cover/video/videoHd zijn ondertekende links naar
//        bingrtv.bingr.online/play.php (6 uur geldig, HMAC-SHA256 met het function-secret BINGRTV_KEY; nooit gelogd).
//        Zonder sleutel: 503 {ok:false, error:"not_configured"}.
//   {action:"event", session, item, surface:"live"|"series", platform, device?, seconds} -> {ok:true}
//        anoniem (geen account-id, e-mail of IP opgeslagen); upsert op session, seconds = maximum tot dan toe.
//        Onbekend item: 404 {ok:false, error:"unknown_item"}.
//   {action:"share", id} -> {ok:true, title, description, cover: ondertekende link (300 s, 16:9-cover)}; alleen zichtbare items,
//        anders 404 {ok:false, error:"unknown_item"}; ongeldig id 400 bad_request.
//   Build 228: {action:"list", v:2} -> {ok, ttl, items:[{…als hierboven, live, inSeries, seriesId|null, season, episode}],
//        series:[{id, title, description, cover, poster|null, sort}]}; zonder `v` blijft het antwoord hierboven (platte lijst).
//        share: id = serie-uuid of video-uuid (video in een zichtbare serie -> gegevens van die serie).
//   400 bad_request · 405 method · 429 rate_limited · 503 unavailable
import { createClient } from "jsr:@supabase/supabase-js@2";
import { clientIp } from "../_shared/ip.ts";
import { MIN_KEY } from "../_shared/bingrtv.ts";
import { isUuid, type ItemRow, type ItemRow2, listView, listViewV2, parseEvent, PER_MINUTE, type SeriesRow, shareTarget, shareView, type ShareRow } from "./logic.ts";

const env = (k: string) => Deno.env.get(k) ?? "";
const db = createClient(env("SUPABASE_URL"), env("SUPABASE_SERVICE_ROLE_KEY"), { auth: { autoRefreshToken: false, persistSession: false } });
const cors = {
  "Access-Control-Allow-Origin": "*",
  "Access-Control-Allow-Headers": "authorization, x-client-info, apikey, content-type",
  "Access-Control-Allow-Methods": "POST, OPTIONS",
  "Access-Control-Max-Age": "86400",
};
const json = (body: unknown, status = 200) =>
  new Response(JSON.stringify(body), { status, headers: { ...cors, "Content-Type": "application/json", "Cache-Control": "no-store" } });

const enc = new TextEncoder();
/** Limietsleutel: gehasht IP (het adres zelf komt nergens terecht). */
async function visitorKey(req: Request): Promise<string> {
  const h = await crypto.subtle.digest("SHA-256", enc.encode(`bingrtv|${clientIp(req)}`));
  return "bingrtv:" + [...new Uint8Array(h)].slice(0, 12).map((x) => x.toString(16).padStart(2, "0")).join("");
}
async function limited(req: Request): Promise<boolean> {
  const { data, error } = await db.rpc("bingr_rate_hit", { p_key: await visitorKey(req), p_max: PER_MINUTE, p_window: 60 });
  if (error) { console.error("bingrtv rate", error.code ?? "fout"); return false; }
  return data === false;
}

Deno.serve(async (req) => {
  if (req.method === "OPTIONS") return new Response(null, { status: 204, headers: cors });
  if (req.method !== "POST") return json({ ok: false, error: "method" }, 405);
  const body = await req.json().catch(() => null) as Record<string, unknown> | null;
  const action = body && typeof body === "object" ? body.action : null;
  if (action !== "list" && action !== "event" && action !== "share") return json({ ok: false, error: "bad_request" }, 400);
  if (action === "event") {
    const ev = parseEvent(body);
    if (!ev) return json({ ok: false, error: "bad_request" }, 400);
    if (await limited(req)) return json({ ok: false, error: "rate_limited" }, 429);
    const { data, error } = await db.rpc("bingr_bingrtv_event", {
      p_session: ev.session, p_item: ev.item, p_surface: ev.surface, p_platform: ev.platform, p_device: ev.device, p_seconds: ev.seconds,
    });
    if (error) { console.error("bingrtv event", error.code ?? "fout"); return json({ ok: false, error: "unavailable" }, 503); }
    return data === false ? json({ ok: false, error: "unknown_item" }, 404) : json({ ok: true });
  }
  if (action === "share") {
    // deelpagina (bingr.online/titel/?btv=<uuid>): alleen zichtbare items; cover 300 s geldig
    if (!isUuid(body!.id)) return json({ ok: false, error: "bad_request" }, 400);
    const skey = env("BINGRTV_KEY").trim();
    if (skey.length < MIN_KEY) return json({ ok: false, error: "not_configured" }, 503);
    if (await limited(req)) return json({ ok: false, error: "rate_limited" }, 429);
    const id = (body!.id as string).toLowerCase();
    const fail = (e: { code?: string }) => { console.error("bingrtv share", e.code ?? "fout"); return json({ ok: false, error: "unavailable" }, 503); };
    const cols = "title,description,cover_path";
    const ser = await db.from("bingrtv_series").select(cols).eq("id", id).eq("visible", true).maybeSingle();
    if (ser.error) return fail(ser.error);
    let item: ShareRow | null = null, itemSeries: ShareRow | null = null;
    if (!ser.data) {
      const it = await db.from("bingrtv_items").select(cols + ",series_id").eq("id", id).eq("visible", true).maybeSingle();
      if (it.error) return fail(it.error);
      if (it.data) {
        item = it.data as ShareRow;
        const sid = (it.data as { series_id?: string | null }).series_id;
        if (sid) {
          const s2 = await db.from("bingrtv_series").select(cols).eq("id", sid).eq("visible", true).maybeSingle();
          if (s2.error) return fail(s2.error);
          itemSeries = (s2.data as ShareRow | null) ?? null;
        }
      }
    }
    const target = shareTarget((ser.data as ShareRow | null) ?? null, item, itemSeries);
    return target ? json(await shareView({ title: target.title, description: target.description, cover_path: target.cover_path }, skey)) : json({ ok: false, error: "unknown_item" }, 404);
  }
  const key = env("BINGRTV_KEY").trim();
  if (key.length < MIN_KEY) return json({ ok: false, error: "not_configured" }, 503);
  if (await limited(req)) return json({ ok: false, error: "rate_limited" }, 429);
  if (body!.v === 2) {
    const [it, se] = await Promise.all([
      db.from("bingrtv_items")
        .select("id,title,description,video_path,cover_path,poster_path,video_hd_path,sort,created_at,series_id,season,episode,show_live,show_series")
        .eq("visible", true).order("sort", { ascending: true }).order("created_at", { ascending: false }).limit(1000),
      db.from("bingrtv_series").select("id,title,description,cover_path,poster_path,sort,created_at")
        .eq("visible", true).order("sort", { ascending: true }).order("created_at", { ascending: false }).limit(200),
    ]);
    if (it.error || se.error) { console.error("bingrtv list v2", (it.error ?? se.error)?.code ?? "fout"); return json({ ok: false, error: "unavailable" }, 503); }
    return json(await listViewV2((it.data ?? []) as ItemRow2[], (se.data ?? []) as SeriesRow[], key));
  }
  const { data, error } = await db.from("bingrtv_items")
    .select("id,title,description,video_path,cover_path,poster_path,video_hd_path,sort")
    .eq("visible", true).order("sort", { ascending: true }).order("created_at", { ascending: false }).limit(500);
  if (error) { console.error("bingrtv list", error.code ?? "fout"); return json({ ok: false, error: "unavailable" }, 503); }
  return json(await listView((data ?? []) as ItemRow[], key));
});

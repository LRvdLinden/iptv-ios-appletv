// Omzet: Apple-aankopen uit App Store Connect (Sales and Trends) naar apple_sales_daily. POST /functions/v1/apple-sales,
// verify_jwt uit; alleen met de header x-apple-sales-secret = function-secret APPLE_SALES_SECRET (pg_cron en de functie
// admin in bingr-beheer) of Authorization: Bearer <service role>. Contract in docs/ACCOUNT.md, "Omzet: Apple (App Store
// Connect)".
//   {action: "run"}                 -> de laatste 7 dagen t/m gisteren (dagelijks via pg_cron bingr-apple-sales)
//   {action: "backfill", from, to}  -> een bereik (YYYY-MM-DD, inclusief, max. 365 dagen; beheer "Apple-omzet bijwerken")
//   {action: "status"}              -> {configured, through, last_run}
//   {action: "notifications"}       -> inhaalronde: mislukte App Store Server Notifications van de laatste 7 dagen (Get Notification
//                                      History, Production en Sandbox) alsnog verwerken -> {configured, found, processed, duplicate, failed, errors}
//                                      (elke 6 uur via pg_cron bingr-apple-notify-catchup)
//   {action: "fx"}                  -> ontbrekende dagkoersen (ECB via frankfurter.app) ophalen voor de verkoopdagen (ook bij run/backfill)
//   {action: "release_state"}       -> per platform (iOS, tvOS) de nieuwste en de Ready-versie met buildnummer, {configured, at, platforms, ready, waiting}
//   {action: "connect"}             -> momentopname van Bingr uit de App Store Connect API (alleen lezen): versies en reviewstatus, builds,
//                                      TestFlight, klantreviews, producten, analytics -> {configured, app, versions, builds, testflight, reviews,
//                                      products, analytics} met per sectie {ok:true,…} of {ok:false,error} (beheer, tab App Store)
// Antwoord {configured, days, ok, empty, not_ready, failed, rows, through, error?: "asc_unauthorized"}. Zonder de secrets ASC_* {configured:false} (200).
// Een rapport dat (nog) niet bestaat geeft 404 bij Apple: geen fout. Een dag met een rapport wordt helemaal overschreven
// (idempotent). Logs: alleen datum, aantal regels en status; nooit de sleutel, de JWT, het vendornummer of de URL.
import { createClient } from "jsr:@supabase/supabase-js@2";
import {
  ascConfig, ascJwt, dailyDays, type DayResult, fetchDay, importAscKey, rangeDays, type SalesRow, summarizeRun, syncDays, throughDate,
} from "../_shared/asc.ts";
import { sameSecret } from "../newsletter/logic.ts";
import { type FxRow, type MissingDay, syncFx } from "../_shared/fx_daily.ts";
import { catchUp } from "../_shared/apple_api.ts";
import { ascGetter, snapshot } from "../_shared/asc_connect.ts";
import { fetchReleaseState } from "../_shared/release_state.ts";
import { processNotification } from "../_shared/apple_notify.ts";

const env = (k: string) => Deno.env.get(k) ?? "";
const admin = createClient(env("SUPABASE_URL"), env("SUPABASE_SERVICE_ROLE_KEY"), { auth: { autoRefreshToken: false, persistSession: false } });
const json = (body: unknown, status = 200) => new Response(JSON.stringify(body), { status, headers: { "Content-Type": "application/json" } });

function allowed(req: Request): boolean {
  if (sameSecret(req.headers.get("x-apple-sales-secret"), env("APPLE_SALES_SECRET"))) return true;
  const auth = req.headers.get("authorization") ?? "";
  return auth.startsWith("Bearer ") && sameSecret(auth.slice(7).trim(), env("SUPABASE_SERVICE_ROLE_KEY"));
}

async function status() {
  const { data, error } = await admin.from("app_settings").select("value").eq("key", "apple_sales_status").maybeSingle();
  if (error) throw new Error("status");
  return (data?.value ?? {}) as Record<string, unknown>;
}

// Dagkoersen: per rapportdag de koers van die dag (apple_fx_daily). Nooit fataal: bij een fout blijft een rij "niet omgerekend".
async function fxStep(max = 60): Promise<{ days: number; stored: number; failed: number }> {
  try {
    const { data, error } = await admin.rpc("bingr_apple_fx_missing", { p_limit: max });
    if (error || !Array.isArray(data)) return { days: 0, stored: 0, failed: 0 };
    const r = await syncFx(data as MissingDay[], fetch, async (rows: FxRow[]) => {
      const { error: e } = await admin.rpc("bingr_apple_fx_put", { p_rows: rows });
      if (e) throw new Error("fx");
    }, max);
    console.log("apple-sales", "fx", r.days, r.stored, r.failed);
    return r;
  } catch {
    return { days: 0, stored: 0, failed: 0 };
  }
}

Deno.serve(async (req) => {
  if (req.method !== "POST") return json({ error: "method_not_allowed" }, 405);
  if (!allowed(req)) return json({ error: "forbidden" }, 403);
  let body: Record<string, unknown> = {};
  try { body = await req.json(); } catch { /* leeg = run */ }
  const action = String(body?.action ?? "run");
  const cfg = ascConfig((k) => Deno.env.get(k));
  try {
    if (action === "status") {
      const s = await status();
      return json({ configured: !!cfg, through: s.through ?? null, last_run: s.last_run ?? null });
    }
    // Inhaalronde: meldingen van Apple (App Store Server Notifications) die niet bij apple-notify zijn aangekomen, uit Get
    // Notification History (App Store Server API, zelfde sleutel); dezelfde verwerking en idempotent. Alleen aantallen terug.
    if (action === "notifications") {
      const r = await catchUp(cfg, (s) => processNotification(admin, s), async (url, init) => {
        const x = await fetch(url, init);
        return { status: x.status, json: () => x.json() };
      });
      console.log("apple-sales", "notifications", r.found, r.processed, r.duplicate, r.failed, r.errors.join(","));
      return json(r);
    }
    if (action === "fx") return json({ configured: !!cfg, fx: await fxStep(400) });
    if (action === "connect") {
      if (!cfg) return json({ configured: false });
      const snap = await snapshot(await ascGetter(cfg));
      console.log("apple-sales", "connect", Object.entries(snap).map(([k, v]) => `${k}:${(v as { ok: boolean }).ok ? "ok" : "fout"}`).join(","));
      return json({ configured: true, at: new Date().toISOString(), ...snap });
    }
    // Stand van de App Store voor de automatische releasemelding (bingr-beheer, functie admin, release_watch): per platform
    // (iOS, tvOS) de nieuwste en de Ready-versie met buildnummer. Alleen lezen; geen sleutel of JWT in een log.
    if (action === "release_state") {
      if (!cfg) return json({ configured: false });
      const st = await fetchReleaseState(await ascGetter(cfg));
      console.log("apple-sales", "release_state", "error" in st ? st.error : `${st.platforms.map((p) => `${p.platform}:${p.ready ? `${p.ready.version}/${p.ready.build}` : "-"}`).join(",")} wacht:${st.waiting ?? "-"}`);
      return json(st);
    }
    if (action !== "run" && action !== "backfill") return json({ error: "bad_action" }, 400);
    if (!cfg) { console.log("apple-sales", action, "niet ingesteld"); return json({ configured: false }); }
    const days = action === "run" ? dailyDays() : rangeDays(body.from, body.to);
    if (!Array.isArray(days)) return json({ error: days.error }, 400);
    const key = await importAscKey(cfg.privateKey);
    const jwt = await ascJwt(key, cfg.keyId, cfg.issuerId);
    const store = async (date: string, rows: SalesRow[]) => {
      const { error } = await admin.rpc("bingr_apple_sales_put", { p_date: date, p_rows: rows });
      if (error) throw new Error("store");
    };
    const results: DayResult[] = await syncDays(days, (d) => fetchDay(fetch, cfg, jwt, d), store);
    for (const r of results) console.log("apple-sales", r.date, r.rows, r.status, r.http ?? "");
    const prev = await status().catch(() => ({} as Record<string, unknown>));
    const through = throughDate(results, typeof prev.through === "string" ? prev.through : null);
    const sum = summarizeRun(results);
    const run = { at: new Date().toISOString(), action, days: days.length, ...sum };
    const { error } = await admin.rpc("bingr_apple_sales_status_set", { p_through: through, p_run: run });
    if (error) console.error("apple-sales", "status niet opgeslagen");
    // 401 van Apple = sleutel, rol of issuer klopt niet: dat moet het beheer zien
    const fx = await fxStep();
    const auth = results.some((r) => r.http === 401 || r.http === 403);
    return json({ configured: true, days: days.length, ...sum, through, fx, ...(auth ? { error: "asc_unauthorized" } : {}) });
  } catch (e) {
    const m = e instanceof Error && /^(asc_key_invalid|store|status)$/.test(e.message) ? e.message : "server_error";
    console.error("apple-sales", action, m);
    return json({ error: m === "asc_key_invalid" ? "asc_key_invalid" : "server_error" }, m === "asc_key_invalid" ? 503 : 500);
  }
});

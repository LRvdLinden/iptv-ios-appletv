// Bingr app-update (build 201): moet deze build bijgewerkt worden? Openbaar, geen login, geen sleutel.
//   POST { platform: "ios"|"ipados"|"tvos"|"macos"|"android"|"androidtv", build: <geheel getal> } (met apikey)
//   200 { ok: true, required: bool, min_build: int, url: string|null } · 400 { ok: false } · 405 · 429 { ok: false }
// required = de groep (apple of android) staat aan in het beheer (app_settings.app_update) én build < min_build.
// Web en Windows horen er niet bij (400). Bij een fout aan de serverkant: required=false (een app wordt nooit geblokkeerd door een storing).
// Geen persoonsgegevens: IP-adres alleen als gehashte sleutel (zout per instantie) voor de limiet, niets in het log.
import { createClient } from "jsr:@supabase/supabase-js@2";
import { clientIp } from "../_shared/ip.ts";
import { decide, Limiter, normalize, parseBody, type Settings } from "./logic.ts";

const CORS = {
  "Access-Control-Allow-Origin": "*",
  "Access-Control-Allow-Methods": "POST, OPTIONS",
  "Access-Control-Allow-Headers": "authorization, x-client-info, apikey, content-type",
  "Access-Control-Max-Age": "86400",
};
const json = (body: unknown, status = 200) =>
  new Response(JSON.stringify(body), { status, headers: { ...CORS, "Content-Type": "application/json; charset=utf-8", "Cache-Control": "no-store" } });

const admin = createClient(Deno.env.get("SUPABASE_URL")!, Deno.env.get("SUPABASE_SERVICE_ROLE_KEY")!, {
  auth: { autoRefreshToken: false, persistSession: false },
});
const limiter = new Limiter(60, 60_000);
const SALT = crypto.getRandomValues(new Uint8Array(16));
let cached: { at: number; s: Settings } | null = null;
const TTL = 30_000;

async function ipKey(req: Request): Promise<string> {
  const d = await crypto.subtle.digest("SHA-256", new Uint8Array([...SALT, ...new TextEncoder().encode(clientIp(req))]));
  return btoa(String.fromCharCode(...new Uint8Array(d).slice(0, 12)));
}

async function settings(): Promise<Settings> {
  if (cached && Date.now() - cached.at < TTL) return cached.s;
  const { data, error } = await admin.from("app_settings").select("value").eq("key", "app_update").maybeSingle();
  if (error) throw new Error("settings");
  const s = normalize(data?.value);
  cached = { at: Date.now(), s };
  return s;
}

Deno.serve(async (req) => {
  if (req.method === "OPTIONS") return new Response(null, { status: 204, headers: CORS });
  if (req.method !== "POST") return json({ ok: false }, 405);
  if (!limiter.allow(await ipKey(req))) return json({ ok: false }, 429);
  const want = parseBody(await req.json().catch(() => null));
  if (!want) return json({ ok: false }, 400);
  try {
    return json(decide(await settings(), want.group, want.build));
  } catch {
    console.error("app-update: instellingen niet te lezen");
    return json({ ok: true, required: false, min_build: 0, url: null });
  }
});

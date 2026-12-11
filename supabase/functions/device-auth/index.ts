// Bingr: tv-koppeling (QR-login) en account verwijderen.
// POST /functions/v1/device-auth met JSON {action, ...}; header `apikey` altijd, `Authorization: Bearer <access_token>` bij approve/delete_account.
//   start           {device}            -> {code, poll_secret, url, expires_in, interval}
//                   build 95: max. 10 per IP per 10 minuten -> 429 {error:"rate_limited"}
//   poll            {code, poll_secret} -> {status: pending|approved|expired, token_hash?, email?}
//                   Account dat de code goedkeurde is geblokkeerd -> 403 {status:"banned", error:"user_banned", banned:true}
//   Alle acties met inloggen: geblokkeerd account -> 401 {error:"user_banned", banned:true, reason:"banned"} (docs/ACCOUNT.md)
//                   Bij approved: POST /auth/v1/verify {type:"magiclink", token_hash} geeft de tv een eigen sessie.
//   code_info       {code}   (ingelogd)  -> {ok, device, kind, label, created_at, age_s, expires_in}
//                   soort apparaat bij een code (naamveld op /koppelen); created_at/age_s (seconden sinds aanmaken, door de server
//                   berekend) en expires_in voor de bevestigingsstap ("zojuist", "3 minuten geleden"). device = wat het apparaat zelf opgaf.
//                   Ongeldige/verlopen code (of al door een ander account goedgekeurd) -> 404 {error:"invalid_code"}
//                   build 95: code_info en approve samen max. 30 per account en 60 per IP per minuut -> 429 {error:"rate_limited"}
//                   en max. 20 FOUTE codes per account en per IP per uur (daarna 429 tot het uur om is; raden van codes)
//   approve         {code, name?} (ingelogd) -> {ok, device, name}
//                   name (optioneel, max. 40 tekens): eigen naam voor het apparaat ("Apple TV - Woonkamer"). Wordt bewaard bij
//                   de code; zodra de tv inlogt en zich aanmeldt (register_device van dezelfde soort, binnen 15 minuten) wordt het
//                   de naam in account_devices met custom_name = true, zodat de standaardnaam van de app hem niet overschrijft.
//                   Te lang -> 400 {error:"name_too_long"}.
//   delete_account  {password} (ingelogd) -> {ok}
//                   H1: huidig wachtwoord verplicht (server controleert het met signInWithPassword op het e-mailadres van het
//                   account). Geen of fout wachtwoord -> 403 {error:"wrong_password"}; max. 5 per account en 20 per IP per
//                   10 minuten -> 429 {error:"rate_limited"}; auth-server onbereikbaar -> 503 {error:"unavailable"}.
//   register_device {device_id, name, platform, app_version?, os_version?} (ingelogd) -> {ok, limit} | 403 {error:"device_limit", limit, plan, devices}
//                   limit = apparatenlimiet van het abonnement (gratis 2 sinds build 157, lifetime 15, of eigen limiet uit het beheer)
//                   build 157: daarna bingr_enforce_free_devices: Gratis houdt alleen de 2 laatst actieve apparaten
//   heartbeat       {device_id, app_version?, os_version?, platform?} (ingelogd) -> {ok, entitlements} | {revoked:true}  (werkt ook "laatst gebruikt" bij)
//                   build 157: Gratis boven de limiet -> de minst recent actieve apparaten gaan weg (dit apparaat dan {revoked:true})
//                   Ongeldig/verlopen token -> 401 {error:"not_signed_in"} (app ververst en probeert opnieuw); auth-server onbereikbaar -> 503.
//   list_devices    {device_id?} (ingelogd) -> {limit, devices:[{device_id,name,platform,created_at,last_seen_at,current}]}
//   rename_device   {device_id, name} (ingelogd) -> {ok}   (eigen naam; register_device overschrijft die niet meer)
//   remove_device   {device_id} (ingelogd) -> {ok}  (trekt de sessie van dat apparaat in)
//   get_sources     {}       (ingelogd)  -> {sources:[…], mainSourceID, updatedAt}
//   put_sources     {sources, mainSourceID} (ingelogd) -> {ok, updatedAt}   (versleuteld opgeslagen)
//                   Build 60: de server voegt samen per bron-id (nieuwste updatedAt wint, ook tombstones); een bron die
//                   alleen op de server staat blijft staan. Verwijderen gaat dus altijd via een tombstone.
//   get_state       {sections?:[naam…]} (ingelogd) -> {sections:{naam:{data, updatedAt}}}
//   put_state       {section, data}      (ingelogd) -> {ok, updatedAt}     (versleuteld; data = willekeurige JSON)
//   delete_state    {section}            (ingelogd) -> {ok}
//                   Trakt-sync (docs/ACCOUNT.md, "Trakt-koppeling: bescherming tegen verouderde tokens"): put_state op `connections`
//                   zet een nieuwer Trakt-token nooit terug naar een ouder (vergelijk trakt.expiresAt, niet updatedAt) en wist
//                   het token niet door een document zonder trakt of met een ouder trakt:null; antwoord dan {ok, updatedAt,
//                   kept:"trakt_token"|"trakt_clear"|"trakt_missing", data:<samengevoegd document>}.
//   trakt_report    {kind, platform?, n?} (ingelogd) -> {ok}   diagnose-teller (alleen soort en platform, nooit tokens; 429 na 120/uur)
//                   build 146: put_state op profile.<id> volgt de pincoderegels (pinHash, _shared/pin.ts): naast een
//                   geldige pinHash is pin altijd null; ongeldige pinHash -> 400 {error:"bad_pin_hash"}.
//   get_profiles    {}                   (ingelogd) -> {profiles:[…], updatedAt}   (build 146, versleuteld; ook tombstones)
//   put_profiles    {profiles:[…]}       (ingelogd) -> {ok, profiles:[samengevoegd], updatedAt}
//                   samenvoegen per id (nieuwste updatedAt/deletedAt wint, hoofdprofiel nooit weg); 400 bad_profiles,
//                   413 too_large (512 KB, 100 stuks), 429 rate_limited (60/min), 503 try_again. Zie docs/ACCOUNT.md "Build 146".
//   maint_seal      {what, after?}  (header x-bingr-maint = BINGR_MAINT_SECRET; workflow Backend) -> {what, processed, next?, done}
//   profiles_status {}              (zelfde header) -> aantallen van de overgang (bingr_profiles_status)
//   Build 146: titels, serietitels, profiel- en apparaatnamen van streams, kijkgeschiedenis en statistieken staan versleuteld
//   in de database (watch.ts); de antwoorden aan de apps zijn ongewijzigd.
//   stream_start    {device_id, profile_id, profile_name, title, kind, content_id, series_id?, series_title?, tz?} (ingelogd)
//                   -> {ok, limit} | 403 {error:"stream_limit", limit, plan, streams:[…]}   (limit: gratis 1, lifetime 3, of eigen limiet;
//                   build 68: series_id/series_title/tz voor statistieken)
//   stream_ping     {device_id, title?, kind?, content_id?, series_id?, series_title?} (ingelogd, elke 30 s) -> {ok} | {stopped:true}
//   stream_stop     {device_id, by_device_id?} (ingelogd) -> {ok}
//                   build 171: device_id mag elk apparaat van hetzelfde account zijn ("Stoppen op dat apparaat"). Met by_device_id
//                   (het apparaat dat stopt) van een ánder apparaat krijgt het gestopte apparaat bij de volgende stream_ping
//                   {stopped:true, reason:"stopped_remotely", by_device_name} (max. 10 min); oudere apps zien gewoon {stopped:true}.
//   build 171: 403 device_limit en stream_limit hebben per apparaat/stream ook last_seen, platform, profile_name en title
//                   (lopende stream), current, en bovenaan suggest_remove (device_limit) / stop_remote:true (stream_limit).
//   crash_report    {platform, app_version, build, os_version, device_model, kind, signature, message, stack, at, count, device_id?}
//                   (ingelogd, of zonder inloggen met een geldige apikey = publishable key) -> {ok, group: new|regressed|known}
//                   400 bad_report {field}, 401 not_signed_in, 413 too_large (64 KB), 429 rate_limited (20/apparaat/uur, 60/account/uur,
//                   zonder inloggen 30/IP/uur). Opgeschoond (crash.ts) en zonder e-mail of account-id opgeslagen. docs/ACCOUNT.md "Build 171".
//                   start/ping/stop schrijven de kijktijd bij in account_watch_stats (max. 3 min per keer).
//   list_streams    {} (ingelogd) -> {limit, streams:[{device_id, device_name, platform, profile_id, profile_name, title, kind, started_at, signed_in_at}]}
//   watch_log       {days?:7} (ingelogd) -> {entries:[{device_name, platform, profile_id, profile_name, title, kind, started_at, ended_at, minutes}]}
//   watch_stats     {period?:"week"|"month"|"year", offset?:0, profile_id?, tz?} (ingelogd) -> statistieken (build 68, zie docs/ACCOUNT.md)
//   delete_watch_stats {profile_id?} (ingelogd) -> {ok}   (zonder profile_id: alle profielen)
//   announcements   {lang?} (ingelogd) -> {items:[]}  (build 62; sinds build 117 altijd leeg: berichten alleen als pushmelding)
//   ping            {}                  -> {ok:true}  (statuscontrole, zonder inloggen)
//   config          {platform?, device_id?} (ingelogd) -> {traktClientID?, traktClientSecret?, openSubtitlesAPIKey?, omdbAPIKey, tmdbAPIKey, entitlements}
//                   build 157: openSubtitlesAPIKey alleen bij Lifetime, bij Gratis "" (abonnement onbekend: veld weg)
//                   security L5: Trakt-sleutels alleen voor Lifetime (functie trakt); max. 60 per uur per account (429 rate_limited).
//                   App-sleutels staan alleen als function-secrets op de server (BINGR_*), nooit in de openbare repo.
//   trakt_oauth     {step:"code"|"poll"|"refresh", client_id?, code?, refresh_token?} (ingelogd, Lifetime) -> {status, data, retryAfter?}
//                   BingrTrack 1.0.2: eigen Trakt-login; status/data zijn het antwoord van Trakt (device/code, device/token, oauth/token).
//                   Het client secret staat alleen als function-secret TRACK_TRAKT_CLIENT_SECRET; max. 600 per uur per account.
//   entitlements    {platform?, device_id?} (ingelogd) -> {plan:"free"|"lifetime", limits:{streams, devices, servers|null},
//                   features:{stats, now_watching, trakt, multi_server, themes}, upgrade:{url, link, price, price_en}}
//                   Abonnementen (Gratis / Lifetime, docs/ACCOUNT.md): limieten en functies uit account_plans (geen rij = gratis),
//                   upgrade.link per platform uit app_settings.upgrade_link (platform uit de aanvraag, anders van het apparaat).
//                   heartbeat geeft hetzelfde object als `entitlements`. Gratis: list_streams, watch_log -> 403
//                   {error:"feature_locked", feature:"now_watching", plan:"free"}; watch_stats -> 403 {…, feature:"stats"}.
//   Build 167 (alleen Lifetime, docs/ACCOUNT.md): entitlements/heartbeat/config krijgen access ("full"|"activate"), iap
//                   {apple, product_id}, upgrade.link_eu_apple en, als app_settings.lifetime_only aan staat, lifetime_only
//                   {enabled, announced, cutover_at, code, code_valid_until, discount_pct, trial_until} (code nooit op een
//                   Apple-platform). stream_start na cutover_at zonder Lifetime (en zonder lopende proefperiode) -> 403
//                   {error:"activation_required", plan:"free"}. register_device koppelt ongeclaimde gastaankopen met het
//                   bevestigde e-mailadres van het account.
//   Build 181 (Bingr Premium, docs/ACCOUNT.md): entitlements/heartbeat/config krijgen altijd `premium` (actief, bron, plan,
//                   verloopt, proef, required, trial_eligible, …). Doet de platformgroep van het account mee
//                   (app_settings.premium), dan bepaalt premium access ("activate" = plan kiezen). Een gespiegeld abonnement
//                   (account_plans source subscription) met premium_until voorbij telt als Gratis. stream_start -> 403
//                   {error:"activation_required", plan:"free", premium:true}. register_device koppelt ook gast-abonnementen.
// Build 200:        zonder plan (access "activate") geeft ook put_sources (alleen een nieuwe server erbij) en approve (tv koppelen)
//                   403 {error:"activation_required", plan:"free", premium:true}. register_device (inloggen op een app) blijft werken.
import { createClient } from "jsr:@supabase/supabase-js@2";
import { buildStats, DEFAULT_TZ, periodRange, todayIn, validTz } from "./stats.ts";
import { cleanDeviceName, deviceKind, deviceTypeLabel } from "./naming.ts";
import { type PasswordCheck, passwordCheckResult } from "./password.ts";
import { BANNED_BODY, bannedUntilActive, isBanError } from "../_shared/ban.ts";
import { clientIp } from "../_shared/ip.ts";
import { countryFor } from "../_shared/country.ts";
import { gunzip, loadTable } from "../_shared/geoip.ts";
import { keyedHash, openField, seal, sealField, unseal } from "../_shared/sealed.ts";
import { normalizePinSection, parsePinHash, validPin } from "../_shared/pin.ts";
import { buildOf, cleanProfiles, PROFILES_BUILD } from "../_shared/profiles.ts";
import { currentMode, profileNames, readProfiles, syncProfiles } from "../_shared/profiles_store.ts";
import { openRows, privateKey, sealedStream } from "./watch.ts";
import {
  featureLocked, limitsFor, normalizePlan, normalizePlatform, PLAN_DEFAULTS, platformFromDevice, type PlanRow,
} from "../_shared/plans.ts";
import { ACTIVATION_REQUIRED, normalizeIap, normalizeLifetime } from "../_shared/lifetime.ts";
import { effectivePlanRow, normalizePremium } from "../_shared/premium.ts";
import { type AllSettings, buildEntitlements, loadSettings } from "../_shared/lifetime_store.ts";
import { claimByEmail } from "../_shared/guest_store.ts";
import { activationRequiredFor } from "../_shared/access.ts";
import {
  BODY_MAX as CRASH_BODY_MAX, cleanCrash, PER_ACCOUNT_PER_HOUR, PER_DEVICE_PER_HOUR, PER_IP_PER_HOUR, validAppKey,
} from "./crash.ts";
import { limitDevices, limitStreams, suggestRemove } from "./limits.ts";
import { clientEvent, counterPlatform } from "../_shared/trakt_state.ts";
import { putConnections as putConnectionsState } from "../_shared/connections_store.ts";
import { addsKidsProfile } from "../_shared/profiles.ts";

const SITE = Deno.env.get("BINGR_SITE") ?? "https://bingr.online";
const admin = createClient(Deno.env.get("SUPABASE_URL")!, Deno.env.get("SUPABASE_SERVICE_ROLE_KEY")!, {
  auth: { autoRefreshToken: false, persistSession: false },
});
const cors = {
  "Access-Control-Allow-Origin": "*",
  "Access-Control-Allow-Headers": "authorization, x-client-info, apikey, content-type",
  "Access-Control-Allow-Methods": "POST, OPTIONS",
  "Access-Control-Max-Age": "86400",
};
const json = (body: unknown, status = 200) =>
  new Response(JSON.stringify(body), { status, headers: { ...cors, "Content-Type": "application/json" } });

const ALPHABET = "ABCDEFGHJKLMNPQRSTUVWXYZ23456789"; // zonder 0/O, 1/I
function randomCode(n = 6) {
  const b = crypto.getRandomValues(new Uint8Array(n));
  return Array.from(b, (x) => ALPHABET[x % ALPHABET.length]).join("");
}
function randomSecret() {
  return Array.from(crypto.getRandomValues(new Uint8Array(24)), (x) => x.toString(16).padStart(2, "0")).join("");
}
const normalize = (c: unknown) => String(c ?? "").toUpperCase().replace(/[^A-Z0-9]/g, "");
function same(a: string, b: string) {
  if (a.length !== b.length) return false;
  let d = 0;
  for (let i = 0; i < a.length; i++) d |= a.charCodeAt(i) ^ b.charCodeAt(i);
  return d === 0;
}
const STREAM_TTL_MS = 90 * 1000; // een stream zonder ping na 90 s telt niet meer mee
function sessionIdFrom(req: Request): string | null {
  try {
    const token = (req.headers.get("Authorization") ?? "").replace(/^Bearer\s+/i, "");
    const part = token.split(".")[1].replace(/-/g, "+").replace(/_/g, "/");
    const claims = JSON.parse(atob(part + "===".slice((part.length + 3) % 4)));
    return typeof claims.session_id === "string" ? claims.session_id : null;
  } catch { return null; }
}
// Abonnement van een account (account_plans; geen rij = gratis). strict: bij een databasefout een fout gooien
// (entitlements -> 500; heartbeat/config laten de entitlements dan weg, de apps houden de laatst bekende). Anders
// security L3: fail closed naar de Gratis-limieten (een uitgelokte databasefout geeft nooit Lifetime). Er wordt nergens
// iets gewist op grond van deze limieten: alleen nieuwe apparaten/streams/servers boven de grens worden geweigerd.
async function planRow(userId: string, strict = false): Promise<PlanRow> {
  const { data, error } = await admin.from("account_plans").select("plan,max_streams,max_devices,source,premium_until").eq("user_id", userId).maybeSingle();
  if (error) {
    console.error("account_plans", error.message);
    if (strict) throw new Error(error.message);
    return { plan: "free" };
  }
  // build 181: verlopen abonnement (spiegel) = Gratis
  return effectivePlanRow(data ?? null);
}
// Instellingen (app_settings upgrade_link, lifetime_only en iap; build 167), 60 s in het geheugen. Bij een fout de
// standaard (alles zoals vóór build 167: Lifetime-only uit, geen koopknop, geen EU-link) en niet in het geheugen.
let settingsCache: { at: number; value: AllSettings } | null = null;
async function appSettings(): Promise<AllSettings> {
  if (settingsCache && Date.now() - settingsCache.at < 60_000) return settingsCache.value;
  try {
    const value = await loadSettings(admin);
    settingsCache = { at: Date.now(), value };
    return value;
  } catch (e) {
    console.error("app_settings", e instanceof Error ? e.message : e);
    return { lifetime: normalizeLifetime(null), iap: normalizeIap(null), euApple: false, upgradeLink: null, premium: normalizePremium(null) };
  }
}
// Build 167: mag dit account afspelen? Bij een databasefout: ja (een storing blokkeert nooit Lifetime-accounts; de
// streamlimiet blijft gelden). Alleen "activate" na cutover_at voor een account dat niet Lifetime is.
// Build 168: per platform (body.platform, anders het geregistreerde apparaat van body.device_id), zoals de entitlements;
// onbekend = groep "other" (Android/web, de strenge kant: de Apple-apps registreren hun apparaat altijd met hun platform).
// Build 181: doet de platformgroep mee voor Premium, dan beslist premiumView (plan nodig en niet actief = "activate").
async function activationRequired(user: Authed, body: Record<string, unknown>): Promise<boolean> {
  // build 201: de regel staat in _shared/access.ts (ook gebruikt door web-proxy, ratings en introdb)
  return await activationRequiredFor(admin, await appSettings(), user, () => callerPlatform(user.id, body));
}
// Platform van de aanvraag (body.platform), anders van het geregistreerde apparaat (body.device_id of het opgegeven platform).
async function callerPlatform(userId: string, body: Record<string, unknown>, devicePlatform?: string | null) {
  const p = normalizePlatform(body.platform);
  if (p) return p;
  if (devicePlatform !== undefined) return platformFromDevice(devicePlatform);
  if (!body.device_id) return null;
  const { data } = await admin.from("account_devices").select("platform").eq("user_id", userId)
    .eq("device_id", String(body.device_id).slice(0, 80)).maybeSingle();
  return platformFromDevice(data?.platform);
}
async function entitlementsFor(user: Authed, body: Record<string, unknown>, devicePlatform?: string | null, strict = false) {
  // security L3: altijd strict, zodat een databasefout nooit "Gratis" als entitlements naar de apps stuurt (strict blijft
  // als parameter voor de aanroepers; zonder strict vangen die de fout af en laten ze de entitlements weg)
  void strict;
  // build 167: met access, iap, upgrade.link_eu_apple en (als Lifetime-only aan staat) lifetime_only (_shared/lifetime.ts)
  const [settings, platform] = await Promise.all([appSettings(), callerPlatform(user.id, body, devicePlatform)]);
  return await buildEntitlements(admin, user.id, user.created_at, platform, settings);
}
// Diagnose-teller voor de Trakt-keten (tabel trakt_sync_stats: dag, platform, soort, aantal; geen account, geen tokens).
// Een fout stopt nooit iets en komt zonder gegevens in het log.
async function traktCount(platform: string, kind: string, n = 1) {
  try {
    const { error } = await admin.rpc("bingr_trakt_count", { p_platform: platform, p_kind: kind, p_n: n });
    if (error && error.code !== "PGRST202") console.error("trakt_count", error.code ?? "fout");
  } catch { /* nooit blokkeren */ }
}
// put_state voor `connections` met bescherming tegen verouderde Trakt-tokens (_shared/connections_store.ts).
async function putConnections(user: Authed, body: Record<string, unknown>, incoming: unknown): Promise<Response> {
  const platform = counterPlatform(await callerPlatform(user.id, body));
  const r = await putConnectionsState(admin, user.id, incoming, { seal, open: open_, count: (kind) => traktCount(platform, kind) });
  // kept: de server heeft het Trakt-deel (of een nieuwer token) bewaard; `data` is het samengevoegde document dat de app mag overnemen
  return json({ ok: true, updatedAt: r.updatedAt, ...(r.kept ? { kept: r.kept, data: r.data } : {}) });
}
async function listDevices(userId: string, current?: string) {
  const { data } = await admin.from("account_devices").select("device_id,name,platform,created_at,last_seen_at,signed_in_at")
    .eq("user_id", userId).order("last_seen_at", { ascending: false });
  return (data ?? []).map((d) => ({ ...d, current: d.device_id === current }));
}
// Eigen naam uit /koppelen toepassen: de oudste klaargezette naam (< 15 min) van dezelfde soort, alleen als dit apparaat ná het
// goedkeuren is ingelogd (signed_in_at), zodat een ander apparaat van dezelfde soort dat toevallig opstart hem niet krijgt.
// De naam krijgt custom_name = true: de standaardnaam van de app overschrijft hem daarna niet meer. Een fout stopt het
// aanmelden nooit.
// Land voor het beheer (alleen de landcode, nooit het IP; _shared/country.ts en _shared/geoip.ts). De land-IP-tabel komt één
// keer per koude start uit de privé-bucket geoip; is hij er na 3 s nog niet, dan dit keer geen land (volgende heartbeat wel).
// Een fout blokkeert niets en komt zonder land, IP of account in het log.
const geoTable = () => loadTable(async () => {
  const { data, error } = await admin.storage.from("geoip").download("country.bin.gz");
  if (error || !data) { console.error("country tabel", error?.name ?? "ontbreekt"); return null; }
  return await gunzip(new Uint8Array(await data.arrayBuffer()));
});
const geoTableQuick = () => Promise.race([geoTable(), new Promise<null>((r) => setTimeout(() => r(null), 3000))]);
// op de achtergrond (EdgeRuntime.waitUntil), zodat het laden van de tabel het antwoord aan de app niet ophoudt
function inBackground(p: Promise<unknown>) {
  const rt = (globalThis as { EdgeRuntime?: { waitUntil?: (p: Promise<unknown>) => void } }).EdgeRuntime;
  if (rt?.waitUntil) rt.waitUntil(p.catch(() => {})); else p.catch(() => {});
}
async function saveCountry(req: Request, userId: string, deviceId: string) {
  let cc: string | null = null;
  try { cc = await countryFor(req, geoTableQuick); } catch { cc = null; }
  if (!cc) return;
  const { error } = await admin.rpc("bingr_set_country", { p_user: userId, p_device: deviceId, p_country: cc });
  if (error && error.code !== "PGRST202") console.error("country", error.code ?? "fout");
}

async function pendingName(userId: string, deviceId: string, platform: string) {
  try {
    const since = new Date(Date.now() - 15 * 60 * 1000).toISOString();
    const { data: p } = await admin.from("device_pending_names").select("id,name,created_at").eq("user_id", userId)
      .eq("kind", deviceKind(platform)).gte("created_at", since).order("created_at", { ascending: true }).limit(1).maybeSingle();
    if (!p) return;
    const { data: d } = await admin.from("account_devices").select("signed_in_at,created_at").eq("user_id", userId).eq("device_id", deviceId).maybeSingle();
    const signedIn = Date.parse(d?.signed_in_at ?? d?.created_at ?? "");
    if (!d || !(signedIn >= Date.parse(p.created_at) - 5000)) return;
    const { data: claimed } = await admin.from("device_pending_names").delete().eq("id", p.id).select("id");
    if (!claimed?.length) return; // al door een gelijktijdige aanmelding gebruikt
    await admin.from("account_devices").update({ name: p.name, custom_name: true }).eq("user_id", userId).eq("device_id", deviceId);
  } catch (e) { console.error("pending_name", e instanceof Error ? e.message : e); }
}
// Build 157: apparatenlimiet Gratis direct afdwingen (Gratis zonder eigen max_devices houdt de 2 laatst actieve apparaten;
// Lifetime en eigen limieten blijven onaangeroerd). Geeft het aantal verwijderde apparaten; bij een fout 0 (alleen loggen,
// zonder id's), zodat inloggen en heartbeat nooit op deze stap vastlopen.
async function enforceFreeDevices(userId: string): Promise<number> {
  const { data, error } = await admin.rpc("bingr_enforce_free_devices", { p_limit: PLAN_DEFAULTS.free.devices, p_user: userId });
  if (error) { console.error("enforce_free_devices", error.message); return 0; }
  return Number((data as { devices?: unknown } | null)?.devices ?? 0) || 0;
}
async function removeDevice(userId: string, deviceId: string) {
  const { data: row } = await admin.from("account_devices").select("session_id").eq("user_id", userId).eq("device_id", deviceId).maybeSingle();
  if (row?.session_id) await admin.rpc("revoke_session", { sid: row.session_id });
  await admin.from("account_devices").delete().eq("user_id", userId).eq("device_id", deviceId);
  await admin.from("account_streams").delete().eq("user_id", userId).eq("device_id", deviceId);
}
// AES-GCM met BINGR_SOURCES_KEY (32 bytes, base64; eenmalig aangemaakt door de Backend-workflow): _shared/sealed.ts.
// Elke seal() krijgt een eigen willekeurige nonce van 12 bytes (veilig tot ~2^32 versleutelingen per sleutel).
const open_ = unseal;
const s80 = (v: unknown) => (v == null ? null : String(v).slice(0, 80));
const s200 = (v: unknown) => (v == null ? null : String(v).slice(0, 200));
// Build 62: appversie ("1.0.0 (62)") en systeemversie, max. 40 tekens; leeg/ontbrekend = niet meegestuurd.
const s40 = (v: unknown) => { const t = v == null ? "" : String(v).trim().slice(0, 40); return t || null; };
async function closeLog(userId: string, deviceId: string) {
  const { data: cur } = await admin.from("account_streams").select("log_id").eq("user_id", userId).eq("device_id", deviceId).maybeSingle();
  if (cur?.log_id) await admin.from("account_watch_log").update({ ended_at: new Date().toISOString() }).eq("id", cur.log_id);
}
// Build 68: kijktijd van de lopende stream op dit apparaat bijschrijven (statistieken); een fout stopt het afspelen nooit.
async function account(userId: string, deviceId: string) {
  const { error } = await admin.rpc("bingr_stream_account", { p_user: userId, p_device: deviceId, p_ttl_seconds: Math.round(STREAM_TTL_MS / 1000) });
  if (error) console.error("stream_account", error.message);
}
async function activeStreams(userId: string) {
  const fresh = new Date(Date.now() - STREAM_TTL_MS).toISOString();
  const { data: rows } = await admin.from("account_streams").select("device_id,profile_id,profile_name,title,kind,started_at,last_ping")
    .eq("user_id", userId).gte("last_ping", fresh).order("started_at", { ascending: true });
  const { data: devs } = await admin.from("account_devices").select("device_id,name,platform,signed_in_at,created_at").eq("user_id", userId);
  const map = new Map((devs ?? []).map((d) => [d.device_id, d]));
  // build 146: titel en profielnaam staan versleuteld (oude rijen nog leesbaar)
  return (await openRows(rows ?? [], ["title", "profile_name"])).map((r) => {
    const d = map.get(r.device_id);
    return { ...r, device_name: d?.name ?? null, platform: d?.platform ?? null, signed_in_at: d?.signed_in_at ?? d?.created_at ?? null };
  });
}
// Ingelogde gebruiker, of een kant-en-klaar foutantwoord: 401 bij een ongeldig/verlopen token (de apps verversen dan
// en proberen het opnieuw), 503 als de auth-server tijdelijk niet antwoordt (nooit uitloggen door een storing).
type Authed = { id: string; email?: string; created_at?: string };
async function authed(req: Request): Promise<Authed | Response> {
  const token = (req.headers.get("Authorization") ?? "").replace(/^Bearer\s+/i, "");
  if (!token || token.split(".").length !== 3) return json({ error: "not_signed_in" }, 401);
  const { data, error } = await admin.auth.getUser(token);
  // geblokkeerd account (ban uit het beheer): 401 {error:"user_banned", banned:true} -> de apps tonen de melding
  // (Android/Samsung TV vernieuwen eerst bij 401; dat geeft door de ban ook user_banned). Zie docs/ACCOUNT.md.
  if (!error && data?.user) return bannedUntilActive((data.user as { banned_until?: string }).banned_until) ? json(BANNED_BODY, 401) : data.user;
  if (isBanError(error)) return json(BANNED_BODY, 401);
  const status = (error as { status?: number } | null)?.status ?? 0;
  return status >= 400 && status < 500 ? json({ error: "not_signed_in" }, 401) : json({ error: "unavailable" }, 503);
}
// build 95: limiet via bingr_rate_hit (schema.sql; p_window = venster in seconden). Een databasefout houdt niets tegen
// (zoals elders: een storing mag inloggen of koppelen niet blokkeren), maar komt wel in de logs.
async function rateLimited(key: string, max: number, windowS = 60): Promise<boolean> {
  const { data, error } = await admin.rpc("bingr_rate_hit", { p_key: key, p_max: max, p_window: windowS });
  if (error) { console.error("rate_hit", key.split(":")[0], error.message); return false; }
  return data === false;
}
// build 95: tv-koppeling raden/afschermen: code_info en approve per account en per IP
const CODE_PER_MIN_USER = 30, CODE_PER_MIN_IP = 60;
async function codeLimited(req: Request, userId: string) {
  return await rateLimited(`da-code:ip:${clientIp(req)}`, CODE_PER_MIN_IP) || await rateLimited(`da-code:u:${userId}`, CODE_PER_MIN_USER)
    || await badCodeBlocked(req, userId);
}
// Koppelcodes raden: alleen FOUTE codes (invalid_code) tellen, max. 20 per IP en 20 per account per uur; daarna 429 tot
// het uur om is. Een gewone gebruiker typt hooguit een paar keer een code verkeerd (de website vraagt pas bij 6 tekens).
const BAD_CODE_PER_HOUR = 20;
async function ratePeek(key: string, max: number, windowS: number): Promise<boolean> {
  const { data, error } = await admin.rpc("bingr_rate_peek", { p_key: key, p_max: max, p_window: windowS });
  if (error) { console.error("rate_peek", key.split(":")[0], error.message); return true; }
  return data !== false;
}
async function badCodeBlocked(req: Request, userId: string) {
  return !(await ratePeek(`da-bad:ip:${clientIp(req)}`, BAD_CODE_PER_HOUR, 3600)) || !(await ratePeek(`da-bad:u:${userId}`, BAD_CODE_PER_HOUR, 3600));
}
async function invalidCode(req: Request, userId: string) {
  await rateLimited(`da-bad:ip:${clientIp(req)}`, BAD_CODE_PER_HOUR, 3600);
  await rateLimited(`da-bad:u:${userId}`, BAD_CODE_PER_HOUR, 3600);
  return json({ error: "invalid_code" }, 404);
}
// H1: delete_account met wachtwoord, per account 5 en per IP 20 pogingen per 10 minuten (wachtwoord raden)
const DELETE_PER_10MIN_USER = 5, DELETE_PER_10MIN_IP = 20;
// Wachtwoord controleren met een losse anon-client (eigen geheugen, niets bewaard): signInWithPassword op het e-mailadres
// van de ingelogde gebruiker. Lukt het, dan wordt die nieuwe sessie meteen weer ingetrokken (alleen die, scope local).
// Het wachtwoord komt nooit in een log.
// build 141: eerst een login-ticket (bingr_login_ticket), zodat de Custom Access Token hook deze wachtwoordcontrole ook
// toelaat als app_settings.login_via_function_required aan staat; account dicht (blokkade per account) = rate_limited.
// Fout wachtwoord telt mee in dezelfde blokkade als de functie login (bingr_login_finish); gelukt = teller weg.
async function passwordOk(userId: string, email: string, password: string, req: Request): Promise<PasswordCheck> {
  const key = Deno.env.get("SUPABASE_ANON_KEY") || req.headers.get("apikey") || "";
  const anon = createClient(Deno.env.get("SUPABASE_URL")!, key, { auth: { autoRefreshToken: false, persistSession: false } });
  const { data: open, error: te } = await admin.rpc("bingr_login_ticket", { p_user: userId });
  if (!te && open === false) return "rate_limited";
  const finish = (result: "ok" | "wrong" | "other") =>
    admin.rpc("bingr_login_finish", { p_user: userId, p_result: result }).then(() => {}, () => {});
  try {
    const { data, error } = await anon.auth.signInWithPassword({ email, password });
    if (data?.session && !error) {
      await anon.auth.signOut({ scope: "local" }).catch(() => {});
      await finish("ok");
      return "ok";
    }
    const res = passwordCheckResult(error as { status?: number; code?: string } | null);
    const code = (error as { code?: string } | null)?.code;
    await finish(res === "wrong" && code === "invalid_credentials" ? "wrong" : "other");
    return res;
  } catch (e) {
    console.error("delete_account wachtwoordcontrole", e instanceof Error ? e.message : e);
    await finish("other");
    return "unavailable";
  }
}
const isoMs = (v: unknown) => { const t = Date.parse(String(v ?? "")); return Number.isFinite(t) ? t : 0; };
const TOMBSTONE_MS = 90 * 864e5;
// Bronnen samenvoegen per id (hoofdletterongevoelig): nieuwste updatedAt (of deletedAt) wint, bij gelijk de nieuwe lijst.
// Een bron die alleen op de server staat blijft staan, zodat een apparaat met een oude lijst niets kan wissen.
function mergeSources(stored: unknown[], incoming: unknown[]) {
  const key = (o: any) => String(o?.id ?? "").toLowerCase();
  const stamp = (o: any) => isoMs(o?.updatedAt) || isoMs(o?.deletedAt);
  const out = new Map<string, any>();
  const loose: unknown[] = [];
  for (const o of stored) { const k = key(o); if (k) out.set(k, o); }
  for (const o of incoming) {
    const k = key(o);
    if (!k) { loose.push(o); continue; }
    const cur = out.get(k);
    if (!cur || stamp(o) >= stamp(cur)) out.set(k, o);
  }
  const cut = Date.now() - TOMBSTONE_MS;
  return [...out.values(), ...loose].filter((o: any) => !(o?.deleted === true && (isoMs(o.deletedAt) || isoMs(o.updatedAt)) < cut));
}

// Build 146: een app van build < 146 meldt zich (register_device/heartbeat) bij een account waarvan de leesbare kopie van de
// profielen leeg is gemaakt (stand "auto"): eerst de kopie terugzetten, zodat die app niet denkt dat er geen profielen zijn
// (hij zou dan zijn lokale lijst als nieuw uploaden). In de stand "mirror" is er altijd een kopie, in "off" nooit.
async function legacyMirror(userId: string, appVersion: unknown) {
  try {
    if (buildOf(appVersion) >= PROFILES_BUILD) return;
    if ((await currentMode(admin)) !== "auto") return;
    const { data } = await admin.from("account_data").select("plain_cleared").eq("user_id", userId).maybeSingle();
    if (data?.plain_cleared) await syncProfiles(admin, userId, null);
  } catch (e) { console.error("legacy_mirror", e instanceof Error ? e.message : "fout"); }
}

// Build 146: onderhoud (workflow Backend, header x-bingr-maint = BINGR_MAINT_SECRET): bestaande gegevens versleutelen,
// in porties. what: profiles (alle account_data-rijen: versleutelen en de leesbare kopie volgens profiles_legacy),
// stats, log, streams (kijkgegevens), messages en inbox_log (support), pins (pincodes in profile.<id> hashen; alleen in de
// stand "off").
// Antwoord {what, processed, next?, done}. Nooit inhoud in het antwoord of de logs.
const MAINT_BUDGET_MS = 35_000;
async function maint(what: string, after: string | null): Promise<Record<string, unknown>> {
  const until = Date.now() + MAINT_BUDGET_MS;
  let processed = 0, failed = 0;
  if (what === "profiles" || what === "pins") {
    if (what === "pins" && (await currentMode(admin)) !== "off") return { what, processed: 0, done: true, skipped: "mode_not_off" };
    let cursor = after;
    while (Date.now() < until) {
      let q = admin.from(what === "profiles" ? "account_data" : "account_state").select(what === "profiles" ? "user_id" : "user_id,section,data")
        .order("user_id").limit(what === "profiles" ? 100 : 50);
      if (what === "pins") q = q.like("section", "profile.%").order("section");
      if (cursor && what === "profiles") q = q.gt("user_id", cursor);
      else if (cursor) {
        const [u, sec] = cursor.split("|");
        q = q.or(`user_id.gt.${u},and(user_id.eq.${u},section.gt.${sec})`);
      }
      const { data, error } = await q;
      if (error) throw new Error(error.message);
      const rows = (data ?? []) as { user_id: string; section?: string; data?: string }[];
      if (!rows.length) return { what, processed, failed, done: true };
      for (const r of rows) {
        if (Date.now() >= until) return { what, processed, failed, next: cursor, done: false };
        try {
          if (what === "profiles") { const res = await syncProfiles(admin, r.user_id, null); if ("error" in res) failed++; }
          else {
            const cur = await open_(r.data!);
            if (cur && typeof cur === "object" && validPin(cur.pin) && !parsePinHash(cur.pinHash)) {
              const n = await normalizePinSection(null, { ...cur, pinHash: null });
              if (!("error" in n)) await admin.from("account_state").update({ data: await seal(n.data) }).eq("user_id", r.user_id).eq("section", r.section!).eq("data", r.data!);
            }
          }
          processed++;
        } catch (e) { failed++; console.error("maint", what, e instanceof Error ? e.message.slice(0, 80) : "fout"); }
        cursor = what === "profiles" ? r.user_id : `${r.user_id}|${r.section}`;
      }
    }
    return { what, processed, failed, next: cursor, done: false };
  }
  if (!["stats", "log", "streams", "messages", "inbox_log"].includes(what)) return { error: "bad_what" };
  while (Date.now() < until) {
    const { data: rows, error } = await admin.rpc("bingr_unsealed", { p_what: what, p_limit: 200 });
    if (error) throw new Error(error.message);
    // deno-lint-ignore no-explicit-any
    const list = (rows ?? []) as any[];
    if (!list.length) return { what, processed, failed, done: true };
    if (what === "stats") {
      const out: Record<string, unknown>[] = [];
      for (const r of list) {
        out.push({
          user_id: r.user_id, profile_id: r.profile_id, day: r.day, kind: r.kind, old_key: r.item_key,
          new_key: await privateKey(r.user_id, r.item_key),
          title: r.title == null ? null : (String(r.title).startsWith("enc1:") ? r.title : await sealField(r.title)),
          profile_name: r.profile_name == null ? null : (String(r.profile_name).startsWith("enc1:") ? r.profile_name : await sealField(r.profile_name)),
        });
      }
      const { error: e2 } = await admin.rpc("bingr_stats_seal", { p_rows: out });
      if (e2) throw new Error(e2.message);
      processed += out.length;
    } else if (what === "log") {
      for (const r of list) {
        const patch: Record<string, unknown> = {};
        for (const f of ["title", "profile_name", "device_name"]) if (r[f] != null && !String(r[f]).startsWith("enc1:")) patch[f] = await sealField(r[f]);
        const { error: e2 } = await admin.from("account_watch_log").update(patch).eq("id", r.id);
        if (e2) { failed++; continue; }
        processed++;
      }
    } else if (what === "messages" || what === "inbox_log") {
      // supportberichten (tekst) en het inbox-logboek (afzender, onderwerp, detail); alleen als de rij nog gelijk is
      const table = what === "messages" ? "support_messages" : "support_inbox_log";
      const fields = what === "messages" ? ["body"] : ["sender", "subject", "detail"];
      for (const r of list) {
        const patch: Record<string, unknown> = {};
        for (const f of fields) if (r[f] != null && !String(r[f]).startsWith("enc1:")) patch[f] = await sealField(r[f]);
        let q = admin.from(table).update(patch).eq("id", r.id);
        if (what === "messages") q = q.eq("body", r.body);
        const { error: e2 } = await q;
        if (e2) { failed++; continue; }
        processed++;
      }
    } else {
      for (const r of list) {
        const s = await sealedStream(r.user_id, r);
        const { error: e2 } = await admin.from("account_streams").update({ ...s, stat_sealed: true })
          .eq("user_id", r.user_id).eq("device_id", r.device_id).eq("stat_sealed", false);
        if (e2) { failed++; continue; }
        processed++;
      }
    }
    if (failed > 50) return { what, processed, failed, done: false };
  }
  return { what, processed, failed, done: false };
}

// Build 171: "Stoppen op dat apparaat". Markering ophalen en meteen weghalen (één keer melden); max. 10 minuten oud.
// Terug de naam van het apparaat dat stopte ("" als die onbekend is), of null als er geen markering is.
async function remoteStop(userId: string, deviceId: string): Promise<string | null> {
  const { data, error } = await admin.from("account_stream_stops").delete().eq("user_id", userId).eq("device_id", deviceId)
    .gte("stopped_at", new Date(Date.now() - 10 * 60_000).toISOString()).select("by_device");
  if (error || !data?.length) return null;
  const by = data[0].by_device;
  if (!by) return "";
  const { data: d } = await admin.from("account_devices").select("name").eq("user_id", userId).eq("device_id", by).maybeSingle();
  return d?.name ?? "";
}

// Build 171: crashrapport (docs/ACCOUNT.md "Build 171"). Ingelogd (account als HMAC), of zonder inloggen alleen met een geldige
// apikey (publishable key van dit project) en een limiet per IP. Nooit inhoud van een rapport in een log.
async function crashReport(req: Request, body: Record<string, unknown>): Promise<Response> {
  if (JSON.stringify(body).length > CRASH_BODY_MAX) return json({ error: "too_large" }, 413);
  let userId: string | null = null;
  if ((req.headers.get("Authorization") ?? "").replace(/^Bearer\s+/i, "").split(".").length === 3) {
    const user = await authed(req);
    if (!(user instanceof Response)) userId = user.id;
    else if (user.status === 503) return user;
  }
  if (!userId) {
    if (!validAppKey(req.headers.get("apikey"), Deno.env.get("SUPABASE_PUBLISHABLE_KEYS"), Deno.env.get("SUPABASE_ANON_KEY"))) {
      return json({ error: "not_signed_in" }, 401);
    }
    if (await rateLimited(`crash:ip:${await keyedHash("crash-ip", clientIp(req))}`, PER_IP_PER_HOUR, 3600)) {
      return json({ error: "rate_limited", retry_after: 3600 }, 429);
    }
  }
  const r = cleanCrash(body);
  if (!r.ok) return json({ error: r.error, field: r.field }, 400);
  const accountHash = userId ? await keyedHash("crash-account", userId) : null;
  const deviceRaw = body.device_id == null ? "" : String(body.device_id).slice(0, 80);
  const deviceHash = deviceRaw ? await keyedHash("crash-device", `${userId ?? "-"}|${deviceRaw}`) : null;
  if (deviceHash && await rateLimited(`crash:d:${deviceHash}`, PER_DEVICE_PER_HOUR, 3600)) return json({ error: "rate_limited", retry_after: 3600 }, 429);
  if (accountHash && await rateLimited(`crash:a:${accountHash}`, PER_ACCOUNT_PER_HOUR, 3600)) return json({ error: "rate_limited", retry_after: 3600 }, 429);
  const { data, error } = await admin.rpc("bingr_crash_report", { p_report: r.report, p_account_hash: accountHash, p_device_hash: deviceHash });
  if (error) { console.error("crash_report", error.code ?? "fout"); return json({ error: "try_again" }, 503); }
  return json({ ok: true, group: (data as { group?: string } | null)?.group ?? "known" });
}

const MAX_BODY = 2 * 1024 * 1024;

Deno.serve(async (req) => {
  if (req.method === "OPTIONS") return new Response("ok", { headers: cors });
  if (req.method !== "POST") return json({ error: "method_not_allowed" }, 405);
  if (Number(req.headers.get("content-length") ?? 0) > MAX_BODY) return json({ error: "too_large" }, 413);
  let body: Record<string, unknown>;
  try {
    const text = await req.text();
    if (text.length > MAX_BODY) return json({ error: "too_large" }, 413);
    body = JSON.parse(text);
  } catch { return json({ error: "bad_json" }, 400); }
  if (!body || typeof body !== "object" || Array.isArray(body)) return json({ error: "bad_json" }, 400);
  try {
    return await handle(req, body);
  } catch (e) {
    // nooit interne details naar buiten; wel in de functielogs
    console.error("device-auth", String(body.action ?? ""), e instanceof Error ? e.message : e);
    return json({ error: "server_error" }, 500);
  }
});

async function handle(req: Request, body: Record<string, unknown>): Promise<Response> {
  switch (body.action) {
    case "ping": // statuspagina: werkt de functie (zonder inloggen, zonder database)
      return json({ ok: true });
    case "start": {
      // build 95: zonder inloggen, dus per IP begrensd (10 per 10 minuten): niemand kan de 10.000 open codes vullen
      if (await rateLimited(`da-start:${clientIp(req)}`, 10, 600)) return json({ error: "rate_limited" }, 429);
      // verlopen codes eerst weg, zodat alleen echt open codes meetellen voor de grens hieronder
      await admin.from("device_codes").delete().lt("expires_at", new Date().toISOString());
      // af en toe voor alle accounts opruimen (oude streams, geschiedenis > 8 dagen)
      if (Math.random() < 0.1) await admin.rpc("bingr_cleanup");
      const { count: open } = await admin.from("device_codes").select("code", { count: "exact", head: true });
      if ((open ?? 0) >= 10000) return json({ error: "try_again" }, 503);
      const device = String(body.device ?? "TV").slice(0, 60);
      for (let i = 0; i < 5; i++) {
        const code = randomCode(), poll_secret = randomSecret();
        const expires = new Date(Date.now() + 10 * 60 * 1000).toISOString();
        const { error } = await admin.from("device_codes").insert({ code, poll_secret, device, expires_at: expires });
        if (!error) return json({ code, poll_secret, url: `${SITE}/koppelen?code=${code}`, expires_in: 600, interval: 3 });
      }
      return json({ error: "try_again" }, 503);
    }
    case "poll": {
      const code = normalize(body.code).slice(0, 12);
      const { data: row } = await admin.from("device_codes").select("*").eq("code", code).maybeSingle();
      if (!row || !same(row.poll_secret, String(body.poll_secret ?? ""))) return json({ status: "expired" });
      if (new Date(row.expires_at) < new Date()) {
        await admin.from("device_codes").delete().eq("code", code);
        return json({ status: "expired" });
      }
      if (!row.user_id) return json({ status: "pending" });
      const { data: u } = await admin.auth.admin.getUserById(row.user_id);
      const email = u?.user?.email;
      if (!email) return json({ status: "expired" });
      // account intussen geblokkeerd: geen sessie voor de tv, wel een duidelijke status (apps tonen de melding)
      if (bannedUntilActive((u.user as { banned_until?: string }).banned_until)) {
        await admin.from("device_codes").delete().eq("code", code);
        return json({ status: "banned", ...BANNED_BODY }, 403);
      }
      const { data: link, error } = await admin.auth.admin.generateLink({ type: "magiclink", email });
      await admin.from("device_codes").delete().eq("code", code);
      // eigen naam uit /koppelen: klaarzetten voor de register_device van dit apparaat (zie pendingName)
      if (!error && row.name) {
        await admin.from("device_pending_names").delete().lt("created_at", new Date(Date.now() - 3600e3).toISOString());
        const { error: pe } = await admin.from("device_pending_names").insert({ user_id: row.user_id, kind: deviceKind(row.device), name: row.name });
        if (pe) console.error("pending_name", pe.message);
      }
      if (error || !link?.properties?.hashed_token) return json({ error: "link_failed" }, 500);
      return json({ status: "approved", token_hash: link.properties.hashed_token, email });
    }
    case "code_info": {
      const user = await authed(req);
      if (user instanceof Response) return user;
      if (await codeLimited(req, user.id)) return json({ error: "rate_limited" }, 429);
      const code = normalize(body.code).slice(0, 12);
      const { data: row } = await admin.from("device_codes").select("device, created_at, expires_at, user_id").eq("code", code).maybeSingle();
      if (!row || new Date(row.expires_at) < new Date() || (row.user_id && row.user_id !== user.id)) return await invalidCode(req, user.id);
      // H1: aanmaaktijdstip voor de bevestigingsstap op /koppelen ("zojuist", "3 minuten geleden"). age_s rekent de server
      // zelf uit, zodat een verkeerd ingestelde klok bij de gebruiker de leeftijd niet verandert. Niets van de aanvrager (IP e.d.).
      const age_s = Math.max(0, Math.round((Date.now() - Date.parse(row.created_at)) / 1000));
      return json({
        ok: true, device: row.device ?? "TV", kind: deviceKind(row.device), label: deviceTypeLabel(row.device),
        created_at: row.created_at, age_s, expires_in: Math.max(0, Math.round((Date.parse(row.expires_at) - Date.now()) / 1000)),
      });
    }
    case "approve": {
      const user = await authed(req);
      if (user instanceof Response) return user;
      if (await codeLimited(req, user.id)) return json({ error: "rate_limited" }, 429);
      const code = normalize(body.code).slice(0, 12);
      const { data: row } = await admin.from("device_codes").select("code, device, expires_at, user_id").eq("code", code).maybeSingle();
      if (!row || new Date(row.expires_at) < new Date()) return await invalidCode(req, user.id);
      if (row.user_id && row.user_id !== user.id) return await invalidCode(req, user.id);
      // build 200: een tv of ander apparaat koppelen kan alleen met een plan (of een oud gratis account); zonder plan eerst de plankeuze
      if (await activationRequired(user, body)) return json({ ...ACTIVATION_REQUIRED, premium: true }, 403);
      const n = cleanDeviceName(body.name, deviceTypeLabel(row.device));
      if ("error" in n) return json({ error: n.error }, 400);
      // alleen een nog niet goedgekeurde code (of je eigen) claimen, ook als twee accounts tegelijk goedkeuren
      const { data: claimed } = await admin.from("device_codes").update({ user_id: user.id, name: n.name }).eq("code", code)
        .or(`user_id.is.null,user_id.eq.${user.id}`).select("code");
      if (!claimed?.length) return json({ error: "invalid_code" }, 404);
      return json({ ok: true, device: row.device, name: n.name });
    }
    case "delete_account": {
      const user = await authed(req);
      if (user instanceof Response) return user;
      // H1: alleen met het huidige wachtwoord, zodat een overgenomen sessie (bv. een tv die via een doorgestuurde
      // koppelcode is gekoppeld) het account niet kan verwijderen. Geen of fout wachtwoord -> 403 {error:"wrong_password"}.
      const password = typeof body.password === "string" ? body.password : "";
      if (!password || password.length > 200 || !user.email) return json({ error: "wrong_password" }, 403);
      if (await rateLimited(`da-del:u:${user.id}`, DELETE_PER_10MIN_USER, 600) || await rateLimited(`da-del:ip:${clientIp(req)}`, DELETE_PER_10MIN_IP, 600)) {
        return json({ error: "rate_limited" }, 429);
      }
      const check = await passwordOk(user.id, user.email, password, req);
      if (check === "rate_limited") return json({ error: "rate_limited" }, 429);
      if (check === "unavailable") return json({ error: "unavailable" }, 503);
      if (check !== "ok") return json({ error: "wrong_password" }, 403);
      // profielfoto's opruimen, daarna de gebruiker (tabellen gaan mee via on delete cascade)
      for (let i = 0; i < 20; i++) {
        const { data: files, error: le } = await admin.storage.from("avatars").list(user.id, { limit: 1000 });
        if (le || !files?.length) break;
        const { error: re } = await admin.storage.from("avatars").remove(files.map((f) => `${user.id}/${f.name}`));
        if (re) break;
      }
      // sessies van gekoppelde apparaten intrekken; alle tabellen (profielen, servers, gegevens, apparaten, streams,
      // geschiedenis, tv-codes) gaan mee via on delete cascade. Aankopen en terugbetalingen blijven (fiscale bewaarplicht,
      // 7 jaar) zonder koppeling aan het account: user_id null via on delete set null (docs/ACCOUNT.md, "Bewaarplicht").
      const { error } = await admin.auth.admin.deleteUser(user.id);
      if (error) { console.error("delete_account", error.message); return json({ error: "delete_failed" }, 500); }
      return json({ ok: true });
    }
    case "register_device": {
      const user = await authed(req);
      if (user instanceof Response) return user;
      const device_id = String(body.device_id ?? "").slice(0, 80);
      if (!device_id) return json({ error: "device_id_missing" }, 400);
      const name = String(body.name ?? "").slice(0, 80), platform = String(body.platform ?? "").slice(0, 40);
      const sid = sessionIdFrom(req);
      const session_id = sid && /^[0-9a-f-]{36}$/i.test(sid) ? sid : null;
      // apparatenlimiet van het abonnement (gratis 2 sinds build 157, lifetime 15, of eigen limiet uit het beheer). Een nieuw
      // apparaat boven de limiet wordt geweigerd; zat het account er al boven, dan houdt enforceFreeDevices de 2 laatst actieve
      const row = await planRow(user.id), limit = limitsFor(row).devices;
      // tellen + toevoegen atomair in de database (slot per account), zodat gelijktijdige logins de limiet niet passeren
      const { data: r, error } = await admin.rpc("bingr_register_device", {
        p_user: user.id, p_device: device_id, p_name: name, p_platform: platform, p_session: session_id, p_limit: limit,
        p_app_version: s40(body.app_version), p_os_version: s40(body.os_version),
      });
      if (error) throw new Error(error.message);
      if (r?.error === "device_limit") {
        // build 171: per apparaat ook last_seen, profiel en titel van een lopende stream, en een voorstel om af te melden
        const devices = limitDevices(await listDevices(user.id, device_id), await activeStreams(user.id));
        return json({ error: "device_limit", limit, plan: normalizePlan(row?.plan), devices, suggest_remove: suggestRemove(devices) }, 403);
      }
      // build 157: een Gratis-account dat nog boven de limiet zat, houdt de 2 laatst actieve (dit apparaat is net actief)
      await enforceFreeDevices(user.id);
      // build 167: inloggen = ongeclaimde gastaankopen met het bevestigde e-mailadres van dit account koppelen (best effort)
      try { await claimByEmail(admin, user.id); } catch (e) { console.error("claim_email", e instanceof Error ? e.message : e); }
      // build 204: sandbox-installatie (TestFlight): nieuw account krijgt 3 dagen volledige toegang, daarna de gewone regel
      if (body.sandbox === true) {
        try { await admin.rpc("bingr_sandbox_install", { p_user: user.id }); } catch (err) { console.error("sandbox_install", err instanceof Error ? err.message : err); }
      }
      await pendingName(user.id, device_id, platform);
      inBackground(saveCountry(req, user.id, device_id));
      await legacyMirror(user.id, body.app_version);
      return json({ ok: true, limit });
    }
    case "heartbeat": {
      const user = await authed(req);
      if (user instanceof Response) return user;
      const device_id = String(body.device_id ?? "").slice(0, 80);
      const { data: row } = await admin.from("account_devices").select("session_id,platform").eq("user_id", user.id).eq("device_id", device_id).maybeSingle();
      if (!row) return json({ revoked: true });
      const sid = sessionIdFrom(req);
      const patch: Record<string, unknown> = { last_seen_at: new Date().toISOString() };
      if (sid && /^[0-9a-f-]{36}$/i.test(sid) && sid !== row.session_id) patch.session_id = sid;
      const av = s40(body.app_version), ov = s40(body.os_version);
      if (av) patch.app_version = av;
      if (ov) patch.os_version = ov;
      await admin.from("account_devices").update(patch).eq("user_id", user.id).eq("device_id", device_id);
      // build 157: Gratis boven de limiet (ook met een oude app): de minst recent actieve apparaten gaan weg; is dit er één, uitloggen
      if (await enforceFreeDevices(user.id) > 0) {
        const { data: still } = await admin.from("account_devices").select("device_id").eq("user_id", user.id).eq("device_id", device_id).maybeSingle();
        if (!still) return json({ revoked: true });
      }
      inBackground(saveCountry(req, user.id, device_id));
      await legacyMirror(user.id, av ?? null);
      // actief vandaag (statistieken); één rij per account per dag
      await admin.from("account_logins").upsert({ user_id: user.id, day: new Date().toISOString().slice(0, 10) },
        { onConflict: "user_id,day", ignoreDuplicates: true });
      // abonnement mee (limieten, functies, upgrade-link): de apps passen het zonder extra aanvraag toe
      let ent: unknown = undefined;
      try { ent = await entitlementsFor(user, body, row.platform ?? null); } catch (e) { console.error("heartbeat entitlements", e instanceof Error ? e.message : e); }
      return json({ ok: true, entitlements: ent });
    }
    case "list_devices": {
      const user = await authed(req);
      if (user instanceof Response) return user;
      const limit = limitsFor(await planRow(user.id)).devices;
      return json({ limit, devices: await listDevices(user.id, body.device_id ? String(body.device_id).slice(0, 80) : undefined) });
    }
    case "rename_device": {
      const user = await authed(req);
      if (user instanceof Response) return user;
      const name = String(body.name ?? "").trim().slice(0, 60);
      if (!name) return json({ error: "name_missing" }, 400);
      const { error } = await admin.from("account_devices").update({ name, custom_name: true })
        .eq("user_id", user.id).eq("device_id", String(body.device_id ?? "").slice(0, 80));
      return error ? json({ error: "rename_failed" }, 500) : json({ ok: true });
    }
    case "remove_device": {
      const user = await authed(req);
      if (user instanceof Response) return user;
      await removeDevice(user.id, String(body.device_id ?? "").slice(0, 80));
      return json({ ok: true });
    }
    case "get_sources": {
      const user = await authed(req);
      if (user instanceof Response) return user;
      const { data: row } = await admin.from("account_sources").select("data,updated_at").eq("user_id", user.id).maybeSingle();
      if (!row) return json({ sources: [], mainSourceID: null, updatedAt: null });
      try {
        const o = await open_(row.data);
        return json({ sources: o.sources ?? [], mainSourceID: o.mainSourceID ?? null, updatedAt: row.updated_at });
      } catch (e) { console.error("get_sources", e instanceof Error ? e.message : e); return json({ error: "decrypt_failed" }, 500); }
    }
    case "put_sources": {
      const user = await authed(req);
      if (user instanceof Response) return user;
      if (!Array.isArray(body.sources)) return json({ error: "bad_sources" }, 400);
      const incoming = body.sources.filter((o) => o && typeof o === "object" && !Array.isArray(o)).slice(0, 100);
      const main = body.mainSourceID == null ? null : String(body.mainSourceID).slice(0, 80);
      const { data: row } = await admin.from("account_sources").select("data").eq("user_id", user.id).maybeSingle();
      let stored: unknown[] = [];
      if (row) {
        try { const o = await open_(row.data); stored = Array.isArray(o?.sources) ? o.sources : []; }
        catch (e) { console.error("put_sources", e instanceof Error ? e.message : e); return json({ error: "decrypt_failed" }, 500); }
      }
      const merged = mergeSources(stored, incoming);
      // security L4: serverlimiet van het abonnement (Gratis 1) ook op de server. Alleen groeien boven de grens wordt
      // geweigerd; wie (van vóór de limiet) al meer servers had, houdt die en kan ze bijwerken of verwijderen.
      const live = (l: unknown[]) => l.filter((o: any) => o && o.deleted !== true).length;
      // build 200: zonder plan (access "activate": nieuw account zonder Lifetime, abonnement of proef, ook niet via Apple) kan er geen
      // server bij, zoals de apps niets kunnen zonder plan; bijwerken en verwijderen van bestaande servers mag wel.
      if (live(merged) > live(stored) && await activationRequired(user, body)) return json({ ...ACTIVATION_REQUIRED, premium: true }, 403);
      const maxServers = limitsFor(await planRow(user.id)).servers;
      if (maxServers != null && live(merged) > Math.max(maxServers, live(stored))) {
        return json({ error: "server_limit", limit: maxServers, feature: "multi_server", plan: "free" }, 403);
      }
      const payload = { sources: merged, mainSourceID: main };
      if (JSON.stringify(payload).length > 512 * 1024) return json({ error: "too_large" }, 413);
      const updated_at = new Date().toISOString();
      const { error } = await admin.from("account_sources").upsert({ user_id: user.id, data: await seal(payload), updated_at });
      if (error) throw new Error(error.message);
      return json({ ok: true, updatedAt: updated_at });
    }
    case "get_state": {
      const user = await authed(req);
      if (user instanceof Response) return user;
      let q = admin.from("account_state").select("section,data,updated_at").eq("user_id", user.id);
      if (Array.isArray(body.sections) && body.sections.length) q = q.in("section", body.sections.slice(0, 100).map((x) => String(x).slice(0, 80)));
      const { data: rows } = await q;
      const out: Record<string, unknown> = {};
      for (const r of rows ?? []) {
        try {
          const data = await open_(r.data);
          // build 146: naast een geldige pinHash is pin altijd null (ook als een rij van vóór de regel nog beide had)
          if (r.section.startsWith("profile.") && data && typeof data === "object" && parsePinHash(data.pinHash) && data.pin != null) data.pin = null;
          out[r.section] = { data, updatedAt: r.updated_at };
        } catch { /* onleesbaar: overslaan */ }
      }
      return json({ sections: out });
    }
    case "put_state": {
      const user = await authed(req);
      if (user instanceof Response) return user;
      const section = String(body.section ?? "");
      if (section.length > 80 || !/^[a-zA-Z0-9._:-]+$/.test(section)) return json({ error: "bad_section" }, 400);
      if (JSON.stringify(body.data ?? null).length > 1024 * 1024) return json({ error: "too_large" }, 413);
      const { count } = await admin.from("account_state").select("section", { count: "exact", head: true }).eq("user_id", user.id);
      if ((count ?? 0) >= 200) {
        const { data: exists } = await admin.from("account_state").select("section").eq("user_id", user.id).eq("section", section).maybeSingle();
        if (!exists) return json({ error: "too_many_sections" }, 413);
      }
      let data: unknown = body.data ?? null;
      // build 146: pincode als hash (docs/ACCOUNT.md "Build 146"); zodra er een pinHash is, staat pin nooit meer leesbaar
      if (section.startsWith("profile.") && data && typeof data === "object" && !Array.isArray(data)) {
        const { data: cur } = await admin.from("account_state").select("data").eq("user_id", user.id).eq("section", section).maybeSingle();
        let stored: unknown = null;
        if (cur?.data) { try { stored = await open_(cur.data); } catch { stored = null; } }
        const n = await normalizePinSection(stored, data);
        if ("error" in n) return json({ error: n.error }, 400);
        data = n.data;
      }
      // Trakt-tokens zijn eenmalig: een verouderd apparaat mag het nieuwere token in het account niet terugzetten
      // (docs/ACCOUNT.md, "Trakt-koppeling: bescherming tegen verouderde tokens"). Vergelijken en schrijven in één
      // compare-and-swap op updated_at; bij een gelijktijdige schrijver opnieuw lezen (max. 4 keer).
      if (section === "connections") return await putConnections(user, body, data);
      const updated_at = new Date().toISOString();
      const { error } = await admin.from("account_state").upsert({ user_id: user.id, section, data: await seal(data), updated_at });
      if (error) throw new Error(error.message);
      return json({ ok: true, updatedAt: updated_at });
    }
    case "trakt_report": {
      // Diagnose: de apps melden alleen de SOORT gebeurtenis (refresh_invalid_grant, queue_flush_failed, …), nooit tokens of
      // titels. De server telt per dag, platform en soort (tabel trakt_sync_stats, geen account) zodat te zien is waarom Trakt-sync faalt.
      const user = await authed(req);
      if (user instanceof Response) return user;
      const kind = clientEvent(body.kind);
      if (!kind) return json({ error: "bad_kind" }, 400);
      if (await rateLimited(`da-trakt:u:${user.id}`, 120, 3600)) return json({ error: "rate_limited" }, 429);
      await traktCount(counterPlatform(body.platform), kind, Math.min(Math.max(Math.floor(Number(body.n) || 1), 1), 50));
      return json({ ok: true });
    }
    case "delete_state": {
      const user = await authed(req);
      if (user instanceof Response) return user;
      await admin.from("account_state").delete().eq("user_id", user.id).eq("section", String(body.section ?? "").slice(0, 80));
      return json({ ok: true });
    }
    case "get_profiles": {
      // build 146: profielen versleuteld (docs/ACCOUNT.md "Build 146"); ook tombstones. Wat een oude app rechtstreeks in
      // account_data.profiles schreef, is meegenomen (en wordt meteen versleuteld bewaard).
      const user = await authed(req);
      if (user instanceof Response) return user;
      const r = await syncProfiles(admin, user.id, null);
      if ("error" in r) {
        if (r.error === "busy") { const x = await readProfiles(admin, user.id); return json({ profiles: x.list, updatedAt: x.row?.updated_at ?? null }); }
        return json({ error: r.error }, 413);
      }
      return json({ profiles: r.list, updatedAt: r.updatedAt });
    }
    case "put_profiles": {
      // build 146: de hele lijst (met tombstones); de server voegt samen per id (nieuwste updatedAt/deletedAt wint) en geeft
      // de samengevoegde lijst terug. Max. 100 profielen (met tombstones) en 512 KB.
      const user = await authed(req);
      if (user instanceof Response) return user;
      const incoming = cleanProfiles(body.profiles);
      if (!incoming) return json({ error: "bad_profiles" }, 400);
      if (JSON.stringify(incoming).length > 512 * 1024) return json({ error: "too_large" }, 413);
      if (await rateLimited(`da-prof:u:${user.id}`, 60, 60)) return json({ error: "rate_limited" }, 429);
      // build 157: een NIEUW kinderprofiel (of een profiel dat kinderprofiel wordt) hoort bij Lifetime. Bestaande
      // kinderprofielen blijven altijd staan en blijven kinderprofiel; alleen controleren als er een kids:true meekomt.
      if (incoming.some((p) => p.kids === true)) {
        const row = await planRow(user.id, true);
        if (normalizePlan(row?.plan) !== "lifetime") {
          const { list: stored } = await readProfiles(admin, user.id);
          if (addsKidsProfile(stored, incoming)) return json(featureLocked("kids_profiles", "free"), 403);
        }
      }
      const r = await syncProfiles(admin, user.id, incoming);
      if ("error" in r) return r.error === "busy" ? json({ error: "try_again" }, 503) : json({ error: r.error }, 413);
      return json({ ok: true, profiles: r.list, updatedAt: r.updatedAt });
    }
    case "maint_seal": {
      // build 146: onderhoud door de workflow Backend (geheim per deploy; zie maint())
      const secret = Deno.env.get("BINGR_MAINT_SECRET") ?? "";
      if (secret.length < 32 || !same(req.headers.get("x-bingr-maint") ?? "", secret)) return json({ error: "forbidden" }, 403);
      const what = String(body.what ?? "");
      const after = typeof body.after === "string" && body.after.length <= 200 ? body.after : null;
      const r = await maint(what, after);
      return json(r, "error" in r ? 400 : 200);
    }
    case "profiles_status": {
      // build 146: stand van de overgang (alleen aantallen), voor de workflow Backend
      const secret = Deno.env.get("BINGR_MAINT_SECRET") ?? "";
      if (secret.length < 32 || !same(req.headers.get("x-bingr-maint") ?? "", secret)) return json({ error: "forbidden" }, 403);
      const { data, error } = await admin.rpc("bingr_profiles_status");
      if (error) throw new Error(error.message);
      return json(data);
    }
    case "stream_start": {
      const user = await authed(req);
      if (user instanceof Response) return user;
      const device_id = String(body.device_id ?? "").slice(0, 80);
      if (!device_id) return json({ error: "device_id_missing" }, 400);
      // build 167: na cutover_at kan een account dat niet Lifetime is niet meer afspelen (ook met een oudere app)
      if (await activationRequired(user, body)) return json({ ...ACTIVATION_REQUIRED, premium: true }, 403);
      // streamlimiet van het abonnement (gratis 1, lifetime 3, of eigen limiet uit het beheer); Bingr-telling,
      // los van de limiet van de IPTV-provider (die controleren de apps zelf bij het afspelen)
      const row = await planRow(user.id), limit = limitsFor(row).streams;
      // verlopen streams weg, tellen, geschiedenis en stream in één transactie met een slot per account,
      // zodat gelijktijdige starts nooit boven de limiet uitkomen
      // build 146: titel, serietitel, profiel- en apparaatnaam versleuteld; de statistiek-uitkomst rekent watch.ts uit
      const sv = await sealedStream(user.id, {
        title: s200(body.title), kind: s80(body.kind), content_id: s200(body.content_id), series_id: s200(body.series_id || null),
        series_title: s200(body.series_title || null), profile_name: s80(body.profile_name),
      });
      const { data: dev } = await admin.from("account_devices").select("name").eq("user_id", user.id).eq("device_id", device_id).maybeSingle();
      const { data: r, error } = await admin.rpc("bingr_stream_start", {
        p_user: user.id, p_device: device_id, p_profile_id: s80(body.profile_id), p_profile_name: sv.profile_name,
        p_title: sv.title, p_kind: s80(body.kind), p_content_id: s200(body.content_id),
        p_limit: limit, p_ttl_seconds: Math.round(STREAM_TTL_MS / 1000),
        p_series_id: s200(body.series_id || null), p_series_title: sv.series_title, p_tz: validTz(body.tz),
        p_sealed: true, p_stat_kind: sv.stat_kind, p_stat_key: sv.stat_key, p_stat_title: sv.stat_title,
        p_device_name: await sealField(dev?.name ?? null),
      });
      if (error) throw new Error(error.message);
      if (r?.error === "stream_limit") {
        // build 171: per stream ook last_seen en current; stop_remote = stream_stop mag op een ander apparaat
        const { data: devs } = await admin.from("account_devices").select("device_id,last_seen_at").eq("user_id", user.id);
        const streams = limitStreams(await activeStreams(user.id), devs ?? [], device_id);
        return json({ error: "stream_limit", limit, plan: normalizePlan(row?.plan), streams, stop_remote: true }, 403);
      }
      // build 171: dit apparaat speelt weer; een oude markering "gestopt op een ander apparaat" vervalt
      await admin.from("account_stream_stops").delete().eq("user_id", user.id).eq("device_id", device_id);
      // af en toe voor alle accounts opruimen (geschiedenis > 8 dagen, oude streams, verlopen tv-codes)
      if (Math.random() < 0.05) await admin.rpc("bingr_cleanup");
      return json({ ok: true, limit });
    }
    case "stream_ping": {
      const user = await authed(req);
      if (user instanceof Response) return user;
      const device_id = String(body.device_id ?? "").slice(0, 80);
      const { data: cur } = await admin.from("account_streams").select("log_id,last_ping,title,kind,content_id,series_id,series_title")
        .eq("user_id", user.id).eq("device_id", device_id).maybeSingle();
      // geen stream, of te lang geen ping (telde al niet meer mee): opnieuw stream_start, zodat de limiet weer geldt.
      // build 171: gestopt vanaf een ander apparaat (stream_stop met by_device_id): reden erbij, de markering is daarmee op
      if (!cur || Date.now() - isoMs(cur.last_ping) > STREAM_TTL_MS) {
        const remote = cur ? null : await remoteStop(user.id, device_id);
        return json(remote ? { stopped: true, reason: "stopped_remotely", by_device_name: remote } : { stopped: true });
      }
      const now = new Date().toISOString();
      const patch: Record<string, unknown> = { last_ping: now };
      if (body.title || body.kind || body.content_id || body.series_id || body.series_title) {
        // build 146: nieuwe titel e.d. = opnieuw versleutelen en de statistiek-uitkomst opnieuw uitrekenen
        const next = {
          title: body.title ? s200(body.title) : await openField(cur.title), kind: body.kind ? s80(body.kind) : cur.kind,
          content_id: body.content_id ? s200(body.content_id) : cur.content_id, series_id: body.series_id ? s200(body.series_id) : cur.series_id,
          series_title: body.series_title ? s200(body.series_title) : await openField(cur.series_title),
        };
        const sv = await sealedStream(user.id, next);
        Object.assign(patch, {
          title: sv.title, kind: next.kind, content_id: next.content_id, series_id: next.series_id, series_title: sv.series_title,
          stat_sealed: true, stat_kind: sv.stat_kind, stat_key: sv.stat_key, stat_title: sv.stat_title,
        });
      }
      // eerst de kijktijd tot nu bijschrijven (op de titel die tot nu liep), dan pas de wijzigingen
      await account(user.id, device_id);
      await admin.from("account_streams").update(patch).eq("user_id", user.id).eq("device_id", device_id);
      if (cur.log_id) await admin.from("account_watch_log").update({ ended_at: now }).eq("id", cur.log_id);
      return json({ ok: true });
    }
    case "stream_stop": {
      const user = await authed(req);
      if (user instanceof Response) return user.status === 401 ? json({ ok: true }) : user;
      const device_id = String(body.device_id ?? "").slice(0, 80);
      // build 171: device_id mag een ander apparaat van hetzelfde account zijn (alles hieronder filtert op user_id)
      const by = body.by_device_id == null ? "" : String(body.by_device_id).slice(0, 80);
      const { data: gone } = await admin.from("account_streams").select("device_id").eq("user_id", user.id).eq("device_id", device_id).maybeSingle();
      await closeLog(user.id, device_id);
      await account(user.id, device_id);
      await admin.from("account_streams").delete().eq("user_id", user.id).eq("device_id", device_id);
      if (gone && by && by !== device_id) {
        const { error } = await admin.from("account_stream_stops").upsert({ user_id: user.id, device_id, by_device: by, stopped_at: new Date().toISOString() });
        if (error) console.error("stream_stops", error.code ?? "fout");
      }
      return json({ ok: true });
    }
    case "list_streams": {
      const user = await authed(req);
      if (user instanceof Response) return user;
      // "Wie kijkt er nu": alleen Lifetime
      const row = await planRow(user.id);
      if (normalizePlan(row?.plan) !== "lifetime") return json(featureLocked("now_watching", "free"), 403);
      return json({ limit: limitsFor(row).streams, streams: await activeStreams(user.id) });
    }
    case "watch_log": {
      const user = await authed(req);
      if (user instanceof Response) return user;
      // kijkgeschiedenis (7 dagen) hoort bij "Nu aan het kijken": alleen Lifetime
      if (normalizePlan((await planRow(user.id))?.plan) !== "lifetime") return json(featureLocked("now_watching", "free"), 403);
      const days = Math.min(Math.max(Number(body.days ?? 7) || 7, 1), 7);
      const since = new Date(Date.now() - days * 864e5).toISOString();
      const { data } = await admin.from("account_watch_log")
        .select("device_name,platform,profile_id,profile_name,title,kind,content_id,started_at,ended_at")
        .eq("user_id", user.id).gte("started_at", since).order("started_at", { ascending: false }).limit(1000);
      const entries = (await openRows(data ?? [], ["title", "profile_name", "device_name"])).map((e) => ({
        ...e, minutes: Math.max(0, Math.round((Date.parse(e.ended_at) - Date.parse(e.started_at)) / 60000)),
      })).filter((e) => e.minutes >= 1 || Date.now() - Date.parse(e.started_at) < 5 * 60000);
      return json({ entries });
    }
    case "watch_stats": {
      const user = await authed(req);
      if (user instanceof Response) return user;
      // statistieken: alleen Lifetime (de kijktijd wordt voor iedereen bijgehouden, dus na upgraden staat alles er al)
      if (normalizePlan((await planRow(user.id))?.plan) !== "lifetime") return json(featureLocked("stats", "free"), 403);
      const tz = validTz(body.tz) ?? DEFAULT_TZ;
      const range = periodRange(body.period, body.offset, todayIn(tz));
      const profileId = body.profile_id == null || body.profile_id === "" ? null : String(body.profile_id).slice(0, 80);
      const { data: raw, error } = await admin.rpc("bingr_watch_stats", {
        p_user: user.id, p_profile: profileId, p_from: range.from, p_to: range.to, p_by_month: range.byMonth,
      });
      if (error) throw new Error(error.message);
      // profielnamen zoals ze nu heten (de statistieken bewaren de naam van toen); build 146: uit de versleutelde profielen
      const names = profileId == null ? await profileNames(admin, user.id) : new Map<string, string>();
      // build 146: titels en profielnamen in de statistieken zijn versleuteld
      const st = (raw ?? {}) as { items?: Record<string, unknown>[]; profiles?: Record<string, unknown>[] };
      if (Array.isArray(st.items)) st.items = await openRows(st.items, ["title"]);
      if (Array.isArray(st.profiles)) st.profiles = await openRows(st.profiles, ["profile_name"]);
      return json(buildStats(st as Parameters<typeof buildStats>[0], range, { profileId, tz, profileNames: names }));
    }
    case "delete_watch_stats": {
      const user = await authed(req);
      if (user instanceof Response) return user;
      let q = admin.from("account_watch_stats").delete().eq("user_id", user.id);
      if (body.profile_id != null && body.profile_id !== "") q = q.eq("profile_id", String(body.profile_id).slice(0, 80));
      const { error } = await q;
      if (error) throw new Error(error.message);
      return json({ ok: true });
    }
    case "announcements": {
      // Build 117: berichten uit het beheer komen alleen nog als pushmelding (docs/PUSH.md). Oude app-builds (vóór de
      // pushmeldingen) vragen dit nog op en tonen dan een banner; ze krijgen een lege lijst, zodat ze niets meer in de app
      // tonen en ook niet vastlopen op een onbekende actie. Inloggen blijft nodig (zelfde antwoord als voorheen bij 401).
      const user = await authed(req);
      if (user instanceof Response) return user;
      return json({ items: [] });
    }
    case "config": {
      const user = await authed(req);
      if (user instanceof Response) return user;
      const env = (k: string) => Deno.env.get(k) ?? "";
      // security L5: app-sleutels niet onbeperkt uitdelen: max. 60 keer per uur per account (de apps vragen ze bij het
      // opstarten en na inloggen), en de Trakt-sleutels alleen aan wie Trakt mag gebruiken (Lifetime). Ontbreekt een veld,
      // dan houden de apps hun opgeslagen waarde (zie AccountService); bij een databasefout dus geen Trakt-velden.
      const { data: okRate, error: rateErr } = await admin.rpc("bingr_rate_hit", { p_key: `config:${user.id}`, p_max: 60, p_window: 3600 });
      if (rateErr) console.error("config rate", rateErr.message);
      else if (okRate !== true) return json({ error: "rate_limited" }, 429);
      let ent: Awaited<ReturnType<typeof entitlementsFor>> | undefined = undefined;
      try { ent = await entitlementsFor(user, body); } catch (e) { console.error("config entitlements", e instanceof Error ? e.message : e); }
      const trakt = ent?.features?.trakt === true;
      // diagnose: waarom kreeg dit apparaat geen Trakt-sleutels (geen account, alleen soort en platform; zie traktCount)
      if (!trakt) inBackground(traktCount(counterPlatform(normalizePlatform(body.platform)), ent === undefined ? "config_trakt_unknown" : "config_trakt_denied"));
      // build 157: OpenSubtitles alleen bij Lifetime. Bij Gratis een lege string (niet weglaten): de apps wissen dan hun
      // opgeslagen serversleutel ("" = geen sleutel), zodat OpenSubtitles ook in oude apps stopt. Kon de server het
      // abonnement niet bepalen (ent ontbreekt), dan het veld weglaten: de apps houden dan hun laatst bekende waarde.
      const os = ent === undefined ? {} : { openSubtitlesAPIKey: ent.features.opensubtitles === true ? env("BINGR_OPENSUBTITLES_API_KEY") : "" };
      return json({
        ...(trakt ? { traktClientID: env("BINGR_TRAKT_CLIENT_ID"), traktClientSecret: env("BINGR_TRAKT_CLIENT_SECRET") } : {}),
        ...os,
        omdbAPIKey: env("BINGR_OMDB_API_KEY"),
        tmdbAPIKey: env("BINGR_TMDB_API_KEY"),
        entitlements: ent,
      });
    }
    case "trakt_oauth": {
      // BingrTrack (1.0.2): eigen Trakt-login per profiel. Het client secret van de Trakt-app van Track staat alleen hier
      // (function-secret TRACK_TRAKT_CLIENT_SECRET); de app vraagt de apparaatcode, de controle en het verversen via deze stap.
      const user = await authed(req);
      if (user instanceof Response) return user;
      if (await rateLimited(`da-trakt-oauth:u:${user.id}`, 600, 3600)) return json({ status: 429, data: null, err: "rate_limited" });
      // Standaard de Trakt-app van Bingr (zelfde secret als `config`); een eigen app voor Track kan met TRACK_TRAKT_CLIENT_SECRET (+ _ID).
      const own = Deno.env.get("TRACK_TRAKT_CLIENT_SECRET") ?? "";
      const secret = own || (Deno.env.get("BINGR_TRAKT_CLIENT_SECRET") ?? "");
      const clientId = String((own ? body.client_id ?? Deno.env.get("TRACK_TRAKT_CLIENT_ID") : Deno.env.get("BINGR_TRAKT_CLIENT_ID")) ?? "").trim();
      if (!secret || !/^[A-Za-z0-9_-]{16,128}$/.test(clientId)) return json({ status: 503, data: null, err: !secret ? "no_secret" : "no_client_id" });
      // Trakt is een Lifetime-functie van het account. Track meldt geen apparaat of platform, en een Lifetime kan per platform
      // gelden (bijv. via Apple): daarom telt Lifetime op één van de platforms mee.
      let ent: Awaited<ReturnType<typeof entitlementsFor>> | undefined = undefined, allowed = false;
      for (const p of [body.platform, "ios", "android", "web"]) {
        try { ent = await entitlementsFor(user, { ...body, platform: p }); } catch (e) { console.error("trakt_oauth entitlements", e instanceof Error ? e.message : e); continue; }
        if (ent?.features?.trakt === true) { allowed = true; break; }
      }
      if (ent === undefined) return json({ status: 503, data: null, err: "entitlements" });
      if (!allowed) return json({ status: 403, data: null, err: "trakt_not_allowed" });
      const step = String(body.step ?? "");
      let path = "", payload: Record<string, unknown> = {};
      if (step === "code") { path = "/oauth/device/code"; payload = { client_id: clientId }; }
      else if (step === "poll") {
        const code = String(body.code ?? "");
        if (!/^[A-Za-z0-9]{8,128}$/.test(code)) return json({ status: 400, data: null, err: "bad_request" });
        path = "/oauth/device/token"; payload = { code, client_id: clientId, client_secret: secret };
      } else if (step === "refresh") {
        const refresh = String(body.refresh_token ?? "");
        if (!/^[A-Za-z0-9._-]{8,512}$/.test(refresh)) return json({ status: 400, data: null, err: "bad_request" });
        path = "/oauth/token";
        payload = { refresh_token: refresh, client_id: clientId, client_secret: secret, redirect_uri: "urn:ietf:wg:oauth:2.0:oob", grant_type: "refresh_token" };
      } else return json({ status: 400, data: null, err: "bad_request" });
      try {
        const r = await fetch("https://api.trakt.tv" + path, {
          method: "POST",
          headers: { "Content-Type": "application/json", "trakt-api-version": "2", "trakt-api-key": clientId, "User-Agent": "BingrTrack" },
          body: JSON.stringify(payload), signal: AbortSignal.timeout(15000),
        });
        let data: unknown = null;
        try { data = await r.json(); } catch { /* geen JSON (bijv. 400 pending of 429) */ }
        // De status van Trakt zit in het antwoord, zodat "wachten op goedkeuring" (400) niet als fout van deze functie telt.
        return json({ status: r.status, data, retryAfter: r.headers.get("retry-after") ?? undefined, ...(r.status >= 400 && r.status !== 400 ? { err: "trakt_" + r.status } : {}) });
      } catch (e) {
        console.error("trakt_oauth", step, e instanceof Error ? e.name : "fout");
        return json({ status: 0, data: null, err: "fetch_failed" });
      }
    }
    case "entitlements": {
      const user = await authed(req);
      if (user instanceof Response) return user;
      return json(await entitlementsFor(user, body, undefined, true));
    }
    case "crash_report":
      return await crashReport(req, body);
    default:
      return json({ error: "unknown_action" }, 400);
  }
}

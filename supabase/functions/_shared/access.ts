// Build 201: mag dit account de dienst gebruiken, of moet het eerst een plan kiezen (activation_required)? Dezelfde regel als
// stream_start in device-auth (build 167/168/181), nu gedeeld zodat ook de proxy's (web-proxy: OpenSubtitles, diagnose, GET met
// token; ratings; introdb) een account zonder plan niet bedienen. Een databasefout laat het toe (een storing blokkeert nooit een
// account met een plan; de limieten blijven gelden). Alleen "activate" voor een account dat nu een plan nodig heeft.
import { accessFor, configGroup, paidGroup } from "./lifetime.ts";
import { type AllSettings, loadSettings } from "./lifetime_store.ts";
import { effectivePlanRow, groupOn, isTestUser, premiumView } from "./premium.ts";
import { premiumInfo } from "./premium_store.ts";
import { type Platform } from "./plans.ts";

// deno-lint-ignore no-explicit-any
type Db = any;
export type AccessUser = { id: string; created_at?: string };
export type PlatformLike = Platform | null | (() => Promise<Platform | null>);

export async function activationRequiredFor(db: Db, s: AllSettings, user: AccessUser, platform: PlatformLike, now = Date.now()): Promise<boolean> {
  const test = isTestUser(s.premium, user.id);
  const premiumMaybe = s.premium.enabled || test;
  if (!s.lifetime.enabled && !premiumMaybe) return false;
  const [{ data, error }, plat] = await Promise.all([
    db.from("account_plans").select("plan,source,premium_until").eq("user_id", user.id).maybeSingle(),
    typeof platform === "function" ? platform().catch(() => null) : Promise.resolve(platform),
  ]);
  if (error) { console.error("account_plans", error.message ?? error.code ?? "fout"); return false; }
  const row = effectivePlanRow(data ?? null, now);
  if (premiumMaybe && groupOn(s.premium, paidGroup(plat), now, test)) {
    const info = await premiumInfo(db, user.id).catch(() => null);
    if (!info) return false; // storing: afspelen mag door
    return premiumView({ settings: s.premium, now, userId: user.id, createdAt: user.created_at, platform: plat, planRow: row, ...info, test }).access === "activate";
  }
  if (!s.lifetime.enabled) return false;
  return accessFor(s.lifetime, row?.plan, user.created_at, now, plat).access === "activate";
}

/** Platform van een aanvraag zonder apparaat-id (ratings, introdb): uit de User-Agent; Apple-apps = ios, de rest = web. */
export const platformFromRequest = (req: Request): Platform => (configGroup(null, req.headers.get("User-Agent")) === "apple" ? "ios" : "web");

// per account kort onthouden (deze diensten worden per titel aangeroepen): "geweigerd" 30 s, "mag" 60 s
const gate = new Map<string, { block: boolean; until: number }>();
/**
 * Build 201: moet dit account eerst een plan kiezen? Voor de kleine diensten zonder eigen plancontrole (ratings, introdb).
 * Een storing laat het toe. `user.created_at` komt uit de auth-gebruiker.
 */
export async function planRequiredForRequest(db: Db, req: Request, user: AccessUser): Promise<boolean> {
  const hit = gate.get(user.id);
  if (hit && hit.until > Date.now()) return hit.block;
  let block = false;
  try { block = await activationRequiredFor(db, await loadSettings(db), user, platformFromRequest(req)); }
  catch (e) { console.error("planRequired", e instanceof Error ? e.message.slice(0, 60) : "fout"); return false; }
  if (gate.size > 5000) gate.clear();
  gate.set(user.id, { block, until: Date.now() + (block ? 30_000 : 60_000) });
  return block;
}

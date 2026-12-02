// Automatische releasemelding (build 219): wat staat er nu "Ready for Distribution" in de App Store, per platform (iOS en tvOS),
// uit de App Store Connect API (alleen lezen, dezelfde sleutel als Omzet Apple). Pure logica met ingespoten fetch, getest in
// release_state_test.ts. De beslissing om te sturen staat in bingr-beheer (functie admin, release_watch.ts); deze functie levert
// alleen de stand. Geen persoonsgegevens; nooit de sleutel of JWT in een log.
import { ASC_BASE, BINGR_APP_ID, fail } from "./asc_connect.ts";

// deno-lint-ignore no-explicit-any
type Obj = Record<string, any>;
type Get = (path: string, params?: Record<string, string | number>) => Promise<{ status: number; json: Obj | null }>;

/** Platforms waarop de melding wacht (macOS laten we er bewust buiten). */
export const WATCH_PLATFORMS = ["IOS", "TV_OS"] as const;
export type WatchPlatform = typeof WATCH_PLATFORMS[number];
/** appStoreState (oud) en appVersionState (nieuw) waarmee een versie voor gebruikers in de store staat. */
export const READY_STATES = ["READY_FOR_SALE", "READY_FOR_DISTRIBUTION"] as const;

const s = (v: unknown, max = 40) => (typeof v === "string" ? v.slice(0, max) : null);
const stateOf = (a: Obj) => s(a?.appStoreState ?? a?.appVersionState, 40);
export const isReady = (state: string | null) => !!state && (READY_STATES as readonly string[]).includes(state);
const created = (v: Obj) => Date.parse(v.attributes?.createdDate ?? "") || 0;
/** Buildnummer: positief geheel getal uit een tekst als "218". */
export function buildNumber(v: unknown): number | null {
  const t = typeof v === "string" ? v.trim() : typeof v === "number" ? String(v) : "";
  if (!/^\d{1,7}$/.test(t)) return null;
  const n = Number(t);
  return n >= 1 ? n : null;
}

export type PlatformState = {
  platform: WatchPlatform;
  /** Nieuwste versie van dit platform (wat er nu speelt, ook in review of nog in voorbereiding). */
  latest: { version: string | null; state: string | null } | null;
  /** Nieuwste versie die live in de store staat; build is het buildnummer dat eraan hangt (null = nog niet op te halen). */
  ready: { id: string; version: string; build: number | null } | null;
};

/** Per platform de nieuwste versie en de nieuwste versie die Ready is. Het buildnummer wordt apart ingevuld (zie fetchReleaseState). */
export function platformStates(versions: Obj[]): PlatformState[] {
  const sorted = [...versions].sort((a, b) => created(b) - created(a));
  return WATCH_PLATFORMS.map((p) => {
    const mine = sorted.filter((v) => v.attributes?.platform === p);
    const l = mine[0];
    const r = mine.find((v) => isReady(stateOf(v.attributes ?? {})) && typeof v.attributes?.versionString === "string");
    return {
      platform: p,
      latest: l ? { version: s(l.attributes?.versionString, 20), state: stateOf(l.attributes ?? {}) } : null,
      ready: r ? { id: String(r.id), version: String(r.attributes.versionString).slice(0, 20), build: null } : null,
    };
  });
}

export type AppleReady = { version: string; build: number } | null;
/**
 * iOS én tvOS moeten allebei Ready zijn voor dezelfde versie met hetzelfde buildnummer. Anders (één van de twee, of ze lopen
 * uiteen) is er niets om te melden en geeft `waiting` aan waarop gewacht wordt.
 */
export function bothReady(states: PlatformState[]): { ready: AppleReady; waiting: string | null } {
  const ios = states.find((x) => x.platform === "IOS"), tv = states.find((x) => x.platform === "TV_OS");
  if (!ios?.ready && !tv?.ready) return { ready: null, waiting: "geen_van_beide" };
  if (!ios?.ready) return { ready: null, waiting: "ios" };
  if (!tv?.ready) return { ready: null, waiting: "tvos" };
  if (ios.ready.version !== tv.ready.version) return { ready: null, waiting: "versie_verschilt" };
  if (ios.ready.build === null || tv.ready.build === null) return { ready: null, waiting: "build_onbekend" };
  if (ios.ready.build !== tv.ready.build) return { ready: null, waiting: "build_verschilt" };
  return { ready: { version: ios.ready.version, build: ios.ready.build }, waiting: null };
}

export type ReleaseState = {
  configured: true; at: string;
  platforms: PlatformState[];
  ready: AppleReady; waiting: string | null;
} | { configured: true; error: string };

/** Haalt de stand op: de versies van de app en per Ready-versie het buildnummer. Elke fout = {error}, nooit een halve stand. */
export async function fetchReleaseState(get: Get, appId = BINGR_APP_ID, now = new Date()): Promise<ReleaseState> {
  const v = await get(`/v1/apps/${encodeURIComponent(appId)}/appStoreVersions`, {
    limit: 50, "fields[appStoreVersions]": "platform,versionString,appStoreState,appVersionState,createdDate" });
  if (v.status !== 200) return { configured: true, error: fail(v.status).error };
  const platforms = platformStates(Array.isArray(v.json?.data) ? v.json!.data : []);
  for (const p of platforms) {
    if (!p.ready) continue;
    const b = await get(`/v1/appStoreVersions/${encodeURIComponent(p.ready.id)}/build`, { "fields[builds]": "version" });
    if (b.status !== 200) return { configured: true, error: fail(b.status).error };
    p.ready.build = buildNumber(b.json?.data?.attributes?.version);
  }
  return { configured: true, at: now.toISOString(), platforms, ...bothReady(platforms) };
}

export { ASC_BASE };

// Verplichte update (build 201): pure logica van de functie app-update (getest in app_update_test.ts).
// Contract: docs/ACCOUNT.md in iptv-ios-appletv, sectie "Build 201: verplichte update".

export const APPLE_STORE_URL = "https://apps.apple.com/nl/app/bingr/id6821401598";
export const ANDROID_APK_URL = "https://bingr.online/apk";
export const GROUPS = ["apple", "android"] as const;
export type Group = typeof GROUPS[number];
const PLATFORMS: Record<string, Group> = {
  ios: "apple", ipados: "apple", tvos: "apple", macos: "apple",
  android: "android", androidtv: "android",
};
export const MAX_BUILD = 100000;

export type GroupSetting = { enabled: boolean; min_build: number; url: string | null };
export type Settings = Record<Group, GroupSetting>;
export type Answer = { ok: true; required: boolean; min_build: number; url: string | null };

/** Groep van een platform; alles wat niet exact een bekend platform is (web, windows, rommel) geeft null. */
export function groupOf(platform: unknown): Group | null {
  return typeof platform === "string" && Object.hasOwn(PLATFORMS, platform) ? PLATFORMS[platform] : null;
}

/** Invoer: {platform, build}; build een geheel getal 0..1.000.000 (getal of reeks cijfers). Anders null. */
export function parseBody(v: unknown): { group: Group; build: number } | null {
  if (!v || typeof v !== "object" || Array.isArray(v)) return null;
  const o = v as Record<string, unknown>;
  const group = groupOf(o.platform);
  if (!group) return null;
  let build: number;
  if (typeof o.build === "number") build = o.build;
  else if (typeof o.build === "string" && /^\d{1,7}$/.test(o.build)) build = Number(o.build);
  else return null;
  if (!Number.isInteger(build) || build < 0 || build > 1_000_000) return null;
  return { group, build };
}

const httpsUrl = (u: unknown): string | null =>
  typeof u === "string" && u.length <= 500 && /^https:\/\/[^\s]+$/.test(u) ? u : null;

/** Instellingen uit app_settings.app_update, met veilige standaardwaarden (alles uit) bij een ontbrekende of kapotte waarde. */
export function normalize(raw: unknown): Settings {
  const r = raw && typeof raw === "object" && !Array.isArray(raw) ? raw as Record<string, unknown> : {};
  const one = (g: unknown): GroupSetting => {
    const o = g && typeof g === "object" && !Array.isArray(g) ? g as Record<string, unknown> : {};
    const mb = typeof o.min_build === "number" && Number.isInteger(o.min_build) && o.min_build >= 0 && o.min_build <= MAX_BUILD ? o.min_build : 0;
    return { enabled: o.enabled === true, min_build: mb, url: httpsUrl(o.url) };
  };
  return { apple: one(r.apple), android: one(r.android) };
}

/** required = groep ingeschakeld én build < min_build. url = ingestelde url, anders de standaardlink van de groep. */
export function decide(s: Settings, group: Group, build: number): Answer {
  const g = s[group];
  return {
    ok: true,
    required: g.enabled && build < g.min_build,
    min_build: g.min_build,
    url: g.url ?? (group === "apple" ? APPLE_STORE_URL : ANDROID_APK_URL),
  };
}

/** Eenvoudige limiet per sleutel (gehashte IP) in het geheugen van de instantie. */
export class Limiter {
  private m = new Map<string, { n: number; reset: number }>();
  constructor(private n: number, private windowMs: number, private maxKeys = 5000) {}
  allow(key: string, now = Date.now()): boolean {
    const e = this.m.get(key);
    if (!e || e.reset <= now) {
      if (this.m.size >= this.maxKeys) this.m.clear();
      this.m.set(key, { n: 1, reset: now + this.windowMs });
      return true;
    }
    e.n++;
    return e.n <= this.n;
  }
}

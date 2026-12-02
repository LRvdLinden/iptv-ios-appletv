// Beheer "App Store": een momentopname van Bingr uit de App Store Connect API (alleen lezen): versies en reviewstatus per
// platform, builds, TestFlight (testers, crashes, feedback), klantreviews (gemiddelde, verdeling, laatste) en de producten
// (abonnementen en Lifetime). Pure logica met ingespoten fetch, getest in asc_connect_test.ts. Dezelfde sleutel (function-secrets
// ASC_*) als Omzet Apple. Geen persoonsgegevens: geen namen of e-mailadressen van testers of recensenten; nooit de sleutel of JWT
// in een log (alleen sectienaam en HTTP-status).
import { ascJwt, importAscKey, type AscConfig } from "./asc.ts";

export const ASC_BASE = "https://api.appstoreconnect.apple.com";
export const BINGR_APP_ID = "6821401598";
export const PLATFORMS = ["IOS", "TV_OS", "MAC_OS"] as const;

// deno-lint-ignore no-explicit-any
type Obj = Record<string, any>;
type Get = (path: string, params?: Record<string, string | number>) => Promise<{ status: number; json: Obj | null }>;
const s = (v: unknown, max = 200) => (typeof v === "string" ? v.slice(0, max) : null);
const n = (v: unknown) => (Number.isFinite(Number(v)) ? Number(v) : null);
const arr = (j: Obj | null): Obj[] => (Array.isArray(j?.data) ? j!.data : []);
const total = (j: Obj | null) => n(j?.meta?.paging?.total);

export type Section<T> = ({ ok: true } & T) | { ok: false; error: string };
export const fail = (status: number): { ok: false; error: string } => ({ ok: false, error: status === 401 || status === 403 ? "asc_forbidden" : status === 404 ? "asc_not_found" : status === 0 ? "asc_unreachable" : "asc_http" });

/** Nieuwste appStoreVersion per platform (op aanmaakdatum), met de laatste reviewinzending van dat platform. */
export function versionsView(versions: Obj[], submissions: Obj[]) {
  const by = new Map<string, Obj>();
  for (const v of [...versions].sort((a, b) => Date.parse(b.attributes?.createdDate ?? "") - Date.parse(a.attributes?.createdDate ?? ""))) {
    const p = s(v.attributes?.platform); if (p && !by.has(p)) by.set(p, v);
  }
  const sub = new Map<string, Obj>();
  for (const x of [...submissions].sort((a, b) => Date.parse(b.attributes?.submittedDate ?? "") - Date.parse(a.attributes?.submittedDate ?? ""))) {
    const p = s(x.attributes?.platform); if (p && !sub.has(p)) sub.set(p, x);
  }
  return PLATFORMS.filter((p) => by.has(p)).map((p) => {
    const a = by.get(p)!.attributes ?? {}; const r = sub.get(p)?.attributes ?? {};
    return { platform: p, version: s(a.versionString, 20), state: s(a.appStoreState ?? a.appVersionState, 40), release_type: s(a.releaseType, 40),
      created: s(a.createdDate, 40), review_state: s(r.state, 40), review_submitted: s(r.submittedDate, 40) };
  });
}
/** Builds met platform en versie uit de included preReleaseVersions. */
export function buildsView(j: Obj | null) {
  const pre = new Map<string, Obj>();
  for (const i of Array.isArray(j?.included) ? j!.included : []) if (i?.type === "preReleaseVersions") pre.set(String(i.id), i.attributes ?? {});
  return arr(j).map((b) => {
    const a = b.attributes ?? {}; const p = pre.get(String(b.relationships?.preReleaseVersion?.data?.id)) ?? {};
    return { build: s(a.version, 20), platform: s(p.platform, 20), version: s(p.version, 20), uploaded: s(a.uploadedDate, 40), state: s(a.processingState, 30), expired: a.expired === true };
  });
}
/** Gemiddelde, verdeling en de laatste reviews. Alleen rating, titel, tekst, land en datum; nooit de naam van de recensent. */
export function reviewsView(rows: Obj[], totalAll: number | null, latest = 10) {
  const dist: Record<string, number> = { "1": 0, "2": 0, "3": 0, "4": 0, "5": 0 };
  let sum = 0, cnt = 0;
  const byTerr: Record<string, number> = {};
  for (const r of rows) {
    const k = n(r.attributes?.rating);
    if (k !== null && k >= 1 && k <= 5) { dist[String(Math.round(k))]++; sum += k; cnt++; }
    const t = s(r.attributes?.territory, 3); if (t) byTerr[t] = (byTerr[t] ?? 0) + 1;
  }
  return {
    total: totalAll ?? cnt, sample: cnt, average: cnt ? Math.round((sum / cnt) * 100) / 100 : null, distribution: dist, territories: byTerr,
    latest: rows.slice(0, latest).map((r) => ({ id: s(r.id, 80), rating: n(r.attributes?.rating), title: s(r.attributes?.title, 150), body: s(r.attributes?.body, 1500),
      territory: s(r.attributes?.territory, 3), created: s(r.attributes?.createdDate, 40) })),
  };
}
export function feedbackView(rows: Obj[]) {
  return rows.map((r) => ({ id: s(r.id, 80), created: s(r.attributes?.createdDate, 40), device: s(r.attributes?.deviceModel, 60), os: s(r.attributes?.osVersion, 30),
    platform: s(r.attributes?.appPlatform ?? r.attributes?.platform, 20), comment: s(r.attributes?.comment, 600) }));
}
export function productsView(subs: Obj[], iaps: Obj[]) {
  return {
    subscriptions: subs.map((x) => ({ product_id: s(x.attributes?.productId, 100), name: s(x.attributes?.name, 100), state: s(x.attributes?.state, 40), period: s(x.attributes?.subscriptionPeriod, 30) })),
    purchases: iaps.map((x) => ({ product_id: s(x.attributes?.productId, 100), name: s(x.attributes?.name, 100), type: s(x.attributes?.inAppPurchaseType, 30), state: s(x.attributes?.state, 40) })),
  };
}

async function sec<T>(f: () => Promise<Section<T>>): Promise<Section<T>> {
  try { return await f(); } catch { return fail(0); }
}

/** De hele momentopname. Een mislukte sectie (bijv. 403 voor één onderdeel) laat de andere ongemoeid. */
export async function snapshot(get: Get, appId = BINGR_APP_ID) {
  const A = `/v1/apps/${appId}`;
  const out: Obj = {};
  await Promise.all([
    (out.app = sec(async () => {
      const r = await get(A, { "fields[apps]": "name,bundleId,primaryLocale,subscriptionStatusUrl,subscriptionStatusUrlVersion" });
      if (r.status !== 200) return fail(r.status);
      const a = r.json?.data?.attributes ?? {};
      return { ok: true as const, name: s(a.name, 80), bundle_id: s(a.bundleId, 80), locale: s(a.primaryLocale, 20), status_url_set: !!a.subscriptionStatusUrl, status_url_version: s(a.subscriptionStatusUrlVersion, 10) };
    })),
    (out.versions = sec(async () => {
      const [v, q] = await Promise.all([
        get(`${A}/appStoreVersions`, { limit: 50, "fields[appStoreVersions]": "platform,versionString,appStoreState,releaseType,createdDate" }),
        get("/v1/reviewSubmissions", { "filter[app]": appId, limit: 20, "fields[reviewSubmissions]": "platform,state,submittedDate" }),
      ]);
      if (v.status !== 200) return fail(v.status);
      return { ok: true as const, platforms: versionsView(arr(v.json), q.status === 200 ? arr(q.json) : []) };
    })),
    (out.builds = sec(async () => {
      const r = await get("/v1/builds", { "filter[app]": appId, limit: 30, sort: "-uploadedDate", include: "preReleaseVersion",
        "fields[builds]": "version,uploadedDate,processingState,expired,preReleaseVersion", "fields[preReleaseVersions]": "version,platform" });
      if (r.status !== 200) return fail(r.status);
      return { ok: true as const, total: total(r.json), latest: buildsView(r.json) };
    })),
    (out.testflight = sec(async () => {
      const [t, g, c, f] = await Promise.all([
        get("/v1/betaTesters", { "filter[apps]": appId, limit: 1 }),
        get("/v1/betaGroups", { "filter[app]": appId, limit: 20, "fields[betaGroups]": "name,isInternalGroup" }),
        get(`${A}/betaFeedbackCrashSubmissions`, { limit: 10, sort: "-createdDate" }),
        get(`${A}/betaFeedbackScreenshotSubmissions`, { limit: 10, sort: "-createdDate" }),
      ]);
      if (t.status !== 200) return fail(t.status);
      return { ok: true as const, testers: total(t.json), groups: g.status === 200 ? arr(g.json).map((x) => ({ name: s(x.attributes?.name, 60), internal: x.attributes?.isInternalGroup === true })) : [],
        crashes: { total: c.status === 200 ? total(c.json) : null, latest: c.status === 200 ? feedbackView(arr(c.json)) : [] },
        feedback: { total: f.status === 200 ? total(f.json) : null, latest: f.status === 200 ? feedbackView(arr(f.json)) : [] } };
    })),
    (out.reviews = sec(async () => {
      const r = await get(`${A}/customerReviews`, { limit: 200, sort: "-createdDate", "fields[customerReviews]": "rating,title,body,createdDate,territory" });
      if (r.status !== 200) return fail(r.status);
      return { ok: true as const, ...reviewsView(arr(r.json), total(r.json)) };
    })),
    (out.products = sec(async () => {
      const g = await get(`${A}/subscriptionGroups`, { limit: 10 });
      if (g.status !== 200) return fail(g.status);
      const subs: Obj[] = [];
      for (const grp of arr(g.json)) {
        const r = await get(`/v1/subscriptionGroups/${encodeURIComponent(String(grp.id))}/subscriptions`, { limit: 20, "fields[subscriptions]": "productId,name,state,subscriptionPeriod" });
        if (r.status === 200) subs.push(...arr(r.json));
      }
      const i = await get(`${A}/inAppPurchasesV2`, { limit: 20, "fields[inAppPurchases]": "productId,name,inAppPurchaseType,state" });
      return { ok: true as const, ...productsView(subs, i.status === 200 ? arr(i.json) : []) };
    })),
    (out.analytics = sec(async () => {
      const r = await get(`${A}/analyticsReportRequests`, { limit: 5 });
      if (r.status !== 200) return fail(r.status);
      return { ok: true as const, requests: arr(r.json).map((x) => ({ access: s(x.attributes?.accessType, 30), stopped: x.attributes?.stoppedDueToInactivity === true })) };
    })),
  ]);
  for (const k of Object.keys(out)) out[k] = await out[k];
  return out;
}

/** Echte fetch met JWT; één JWT voor de hele momentopname. */
export async function ascGetter(cfg: AscConfig, f: typeof fetch = fetch, nowMs = Date.now()): Promise<Get> {
  const key = await importAscKey(cfg.privateKey);
  const jwt = await ascJwt(key, cfg.keyId, cfg.issuerId, nowMs);
  return async (path, params = {}) => {
    const qs = new URLSearchParams(Object.entries(params).map(([k, v]) => [k, String(v)])).toString();
    try {
      const r = await f(`${ASC_BASE}${path}${qs ? `?${qs}` : ""}`, { headers: { Authorization: `Bearer ${jwt}` } });
      let json: Obj | null = null;
      try { json = await r.json(); } catch { /* geen json */ }
      return { status: r.status, json };
    } catch { return { status: 0, json: null }; }
  };
}

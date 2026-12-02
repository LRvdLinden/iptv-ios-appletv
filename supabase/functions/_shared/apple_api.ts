// App Store Server API (alleen Get Notification History): meldingen ophalen die Apple niet bij apple-notify kon afleveren
// (Production probeert vijf keer, Sandbox één keer; een storing bij ons kan dus een terugbetaling kosten). Pure logica met
// ingespoten fetch en verwerking, getest in apple_api_test.ts. Dezelfde App Store Connect-sleutel (function-secrets ASC_*) als
// Omzet Apple. Nooit de sleutel, de JWT of een signedPayload in een log; alleen aantallen.
import { APPLE_BUNDLE_ID } from "./apple.ts";
import { ascJwt, importAscKey, type AscConfig } from "./asc.ts";

export const SERVER_API = { production: "https://api.storekit.itunes.apple.com", sandbox: "https://api.storekit-sandbox.itunes.apple.com" } as const;
export type ApiEnv = keyof typeof SERVER_API;
/** Hoever terug we kijken (Apple: hoogstens 180 dagen); het is idempotent, dus ruim is veilig. */
export const HISTORY_DAYS = 7;
export const MAX_PAGES = 10;
export const MAX_NOTIFICATIONS = 500;

export type HistoryPage = { payloads: string[]; hasMore: boolean; token: string | null };
/** Antwoord van Get Notification History: {notificationHistory:[{signedPayload,…}], hasMore, paginationToken}. */
export function parseHistory(j: unknown): HistoryPage {
  const o = (j && typeof j === "object" ? j : {}) as Record<string, unknown>;
  const list = Array.isArray(o.notificationHistory) ? o.notificationHistory : [];
  const payloads = list.flatMap((x) => {
    const s = (x as Record<string, unknown> | null)?.signedPayload;
    return typeof s === "string" && s.length > 0 && s.length <= 64 * 1024 ? [s] : [];
  });
  const token = typeof o.paginationToken === "string" && /^[A-Za-z0-9._~+/=-]{1,2000}$/.test(o.paginationToken) ? o.paginationToken : null;
  return { payloads, hasMore: o.hasMore === true && token !== null, token };
}
export const historyUrl = (env: ApiEnv, token: string | null) =>
  `${SERVER_API[env]}/inApps/v1/notifications/history${token ? `?paginationToken=${encodeURIComponent(token)}` : ""}`;
/** onlyFailures: alleen meldingen waarvan de laatste aflevering mislukte (een latere geslaagde herhaling telt niet meer). */
export const historyBody = (nowMs: number, days = HISTORY_DAYS) => ({ startDate: nowMs - days * 86_400_000, endDate: nowMs, onlyFailures: true });

export type CatchUp = { configured: boolean; found: number; processed: number; duplicate: number; failed: number; errors: string[] };
type Fetch = (url: string, init: { method: string; headers: Record<string, string>; body: string }) => Promise<{ status: number; json: () => Promise<unknown> }>;
type Proc = (signedPayload: string) => Promise<{ ok: true; result: string } | { ok: false }>;

/**
 * Haalt per omgeving (Production en Sandbox) de mislukte meldingen van de laatste dagen op en verwerkt ze met `process`
 * (zelfde code als apple-notify, idempotent via notificationUUID). Een fout bij één omgeving stopt de andere niet.
 */
export async function catchUp(cfg: AscConfig | null, process: Proc, f: Fetch, nowMs = Date.now()): Promise<CatchUp> {
  const out: CatchUp = { configured: !!cfg, found: 0, processed: 0, duplicate: 0, failed: 0, errors: [] };
  if (!cfg) return out;
  const key = await importAscKey(cfg.privateKey);
  for (const env of ["production", "sandbox"] as ApiEnv[]) {
    let token: string | null = null;
    for (let page = 0; page < MAX_PAGES; page++) {
      const jwt = await ascJwt(key, cfg.keyId, cfg.issuerId, nowMs, 10 * 60, APPLE_BUNDLE_ID);
      let r: Awaited<ReturnType<Fetch>>;
      try {
        r = await f(historyUrl(env, token), { method: "POST", headers: { Authorization: `Bearer ${jwt}`, "Content-Type": "application/json" }, body: JSON.stringify(historyBody(nowMs)) });
      } catch { out.errors.push(`${env}:network`); break; }
      if (r.status !== 200) { out.errors.push(`${env}:http_${r.status}`); break; }
      let p: HistoryPage;
      try { p = parseHistory(await r.json()); } catch { out.errors.push(`${env}:bad_json`); break; }
      for (const s of p.payloads) {
        if (out.found >= MAX_NOTIFICATIONS) break;
        out.found++;
        const o = await process(s);
        if (!o.ok) out.failed++; else if (o.result === "duplicate") out.duplicate++; else out.processed++;
      }
      if (!p.hasMore || out.found >= MAX_NOTIFICATIONS) break;
      token = p.token;
    }
  }
  return out;
}

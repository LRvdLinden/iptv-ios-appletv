// Dagkoersen voor de Apple-omzet: ECB-koersen via frankfurter.app (gratis, geen sleutel), per rapportdag. Opslag in
// apple_fx_daily als EUR per 1 eenheid (= 1 / koers van frankfurter, dat EUR als basis geeft). Fouten zijn nooit fataal:
// zonder koers blijft een verkooprij "niet omgerekend" in het beheer. Geen persoonsgegevens, geen geheimen.
export type FxRow = { date: string; currency: string; eur_per_unit: number };
export type MissingDay = { date: string; currencies: string[] };
export type FxFetch = (url: string, init: RequestInit) => Promise<Response>;

const DATE = /^\d{4}-\d{2}-\d{2}$/;
const CUR = /^[A-Z]{3}$/;

/** URL voor één dag; null bij een ongeldige datum of valuta. */
export function fxUrl(date: string, currencies: string[]): string | null {
  const cs = [...new Set(currencies)].filter((c) => CUR.test(c) && c !== "EUR").sort();
  if (!DATE.test(date) || !cs.length || cs.length > 30) return null;
  return `https://api.frankfurter.app/${date}?from=EUR&to=${cs.join(",")}`;
}

/** Antwoord van frankfurter -> rijen (onder de gevraagde datum: een weekend krijgt de koers van de laatste werkdag). */
export function parseFx(date: string, currencies: string[], body: unknown): FxRow[] {
  const rates = body && typeof body === "object" ? (body as { rates?: unknown }).rates : null;
  if (!rates || typeof rates !== "object") return [];
  const out: FxRow[] = [];
  for (const c of [...new Set(currencies)]) {
    const r = (rates as Record<string, unknown>)[c];
    if (typeof r === "number" && Number.isFinite(r) && r > 0) {
      const v = Math.round((1 / r) * 1e8) / 1e8;
      if (v > 0 && v < 100000) out.push({ date, currency: c, eur_per_unit: v });
    }
  }
  return out;
}

/** Eén dag ophalen; bij elke fout (netwerk, status, vorm) een lege lijst. */
export async function fetchFxDay(fetcher: FxFetch, date: string, currencies: string[]): Promise<FxRow[]> {
  const url = fxUrl(date, currencies);
  if (!url) return [];
  try {
    const res = await fetcher(url, { headers: { Accept: "application/json" }, signal: AbortSignal.timeout(8000) });
    if (!res.ok) { await res.body?.cancel(); return []; }
    return parseFx(date, currencies, await res.json());
  } catch {
    return [];
  }
}

/** Ontbrekende dagen ophalen (max. `max` dagen per ronde) en opslaan; alleen aantallen terug. */
export async function syncFx(
  missing: MissingDay[], fetcher: FxFetch, store: (rows: FxRow[]) => Promise<void>, max = 60,
): Promise<{ days: number; stored: number; failed: number }> {
  let stored = 0, failed = 0, days = 0;
  for (const m of missing.slice(0, max)) {
    days++;
    const rows = await fetchFxDay(fetcher, m.date, m.currencies);
    if (!rows.length) { failed++; continue; }
    try { await store(rows); stored += rows.length; } catch { failed++; }
  }
  return { days, stored, failed };
}

// BingrTV (build 226): pure logica van de functie bingrtv (verzoeken valideren, items -> antwoord). Getest in bingrtv_test.ts.
import { expiry, LINK_TTL, signedUrl } from "../_shared/bingrtv.ts";

export const PLATFORMS = ["ios", "ipados", "tvos", "macos", "android", "androidtv", "web", "windows"] as const;
export const SURFACES = ["live", "series"] as const;
export const MAX_SECONDS = 86400;
/** Verzoeken per minuut per bezoeker (gehasht IP, alleen in de tellertabel; list en event samen). */
export const PER_MINUTE = 120;

const UUID = /^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$/i;
export const isUuid = (v: unknown): v is string => typeof v === "string" && UUID.test(v);

/** Apparaatnaam: alleen letters, cijfers, spatie en , . - _ ; max. 40 tekens; leeg = null. */
export function cleanDevice(v: unknown): string | null {
  if (typeof v !== "string") return null;
  const s = v.replace(/[^\p{L}\p{N} ,._-]/gu, "").replace(/ {2,}/g, " ").trim().slice(0, 40).trim();
  return s || null;
}

export type EventIn = { session: string; item: string; surface: "live" | "series"; platform: string; device: string | null; seconds: number };

/** Verzoek {action:"event", …} -> geldige waarden of null. Seconden: heel getal, 0..86400 (te veel wordt afgekapt, negatief = ongeldig). */
export function parseEvent(b: unknown): EventIn | null {
  if (!b || typeof b !== "object" || Array.isArray(b)) return null;
  const o = b as Record<string, unknown>;
  if (!isUuid(o.session) || !isUuid(o.item)) return null;
  if (!(SURFACES as readonly string[]).includes(String(o.surface))) return null;
  const platform = String(o.platform ?? "").toLowerCase();
  if (!(PLATFORMS as readonly string[]).includes(platform)) return null;
  if (typeof o.seconds !== "number" || !Number.isFinite(o.seconds) || o.seconds < 0) return null;
  return {
    session: o.session.toLowerCase(), item: o.item.toLowerCase(), surface: o.surface as "live" | "series", platform,
    device: cleanDevice(o.device), seconds: Math.min(Math.floor(o.seconds), MAX_SECONDS),
  };
}

export type ItemRow = {
  id: string; title: string; description: string | null; video_path: string; cover_path: string; video_hd_path: string | null; poster_path?: string | null; sort: number;
};
export type ItemOut = { id: string; title: string; description: string; cover: string; poster: string | null; video: string; videoHd: string | null; sort: number };

/** Rij uit bingrtv_items -> item met ondertekende links (alle drie met hetzelfde verloop). */
export async function itemView(r: ItemRow, key: string, exp: number): Promise<ItemOut> {
  return {
    id: r.id, title: r.title, description: r.description ?? "",
    cover: await signedUrl(key, r.cover_path, exp), poster: r.poster_path ? await signedUrl(key, r.poster_path, exp) : null, video: await signedUrl(key, r.video_path, exp),
    videoHd: r.video_hd_path ? await signedUrl(key, r.video_hd_path, exp) : null, sort: r.sort,
  };
}

/** Geldigheid van de coverlink bij {action:"share"} (seconden). */
export const SHARE_TTL = 300;
export type ShareRow = { title: string; description: string | null; cover_path: string };
/** Antwoord op {action:"share"}: titel, beschrijving en de 16:9-cover als ondertekende link van 300 s. */
export async function shareView(r: ShareRow, key: string, nowMs = Date.now()) {
  return { ok: true as const, title: r.title, description: r.description ?? "", cover: await signedUrl(key, r.cover_path, expiry(nowMs, SHARE_TTL)) };
}

/** Antwoord op {action:"list"}; de rijen komen al gesorteerd uit de database (sort oplopend, daarna created_at aflopend). */
export async function listView(rows: ItemRow[], key: string, nowMs = Date.now()): Promise<{ ok: true; items: ItemOut[]; ttl: number }> {
  const exp = expiry(nowMs, LINK_TTL);
  return { ok: true, items: await Promise.all(rows.map((r) => itemView(r, key, exp))), ttl: LINK_TTL };
}

// BingrTV (build 226): paden en ondertekende links van bingrtv.bingr.online. Pure hulpjes zonder netwerk of database.
// DEZE FILE STAAT IN TWEE REPO'S EN MOET GELIJK BLIJVEN: iptv-ios-appletv/supabase/functions/_shared/bingrtv.ts (functie bingrtv)
// en bingr-beheer/supabase/functions/_shared/bingrtv.ts (functie admin). Wijzig altijd allebei.
//
// Pad = relatief aan de root van https://bingrtv.bingr.online, zonder leidende slash, bv. "noorse-kerst/film_4K.mp4". In de database staat
// alleen het pad. Link: https://bingrtv.bingr.online/play.php?f=<encodeURIComponent(pad)>&e=<unix-verlooptijd>&s=<hex>,
// s = HMAC-SHA256(sleutel, pad + "|" + e) in kleine hex; de sleutel (function-secret BINGRTV_KEY, UTF-8-string) staat nooit in de repo of een log.
// play.php (bingr-beheer/bingrtv-hosting) controleert hetzelfde met dezelfde sleutel uit ../bingrtv.key.

export const BINGRTV_HOST = "bingrtv.bingr.online";
export const BINGRTV_BASE = `https://${BINGRTV_HOST}`;
/** Geldigheid van de links in de lijst (seconden). */
export const LINK_TTL = 21600;
/** Minimale sleutellengte (openssl rand -hex 32 = 64 tekens). */
export const MIN_KEY = 32;
export const VIDEO_EXT = ["mp4"] as const;
export const COVER_EXT = ["jpg", "jpeg", "png", "webp"] as const;
export type MediaKind = "video" | "cover";

const enc = new TextEncoder();
const SEGMENT = /^[\p{L}\p{N}][\p{L}\p{N} ._()+,@~-]*$/u;
const MAX_PATH = 300;

export type PathResult = { ok: true; path: string } | { ok: false; error: "bad_url" | "bad_host" | "bad_path" | "bad_extension" };

/**
 * Een door de beheerder geplakte URL (https://bingrtv.bingr.online/…) -> het pad. Andere hosts, http, inloggegevens, poort, query,
 * hash, "..", backslashes, gecodeerde slashes/punten/nullen, lege of verborgen (.) segmenten en andere bestandstypen worden geweigerd.
 */
export function parseMediaUrl(input: unknown, kind: MediaKind): PathResult {
  if (typeof input !== "string") return { ok: false, error: "bad_url" };
  const raw = input.trim();
  if (!raw || raw.length > 600 || /[\u0000-\u001f\u007f\\\s]/.test(raw.replace(/ /g, "%20")) || raw.includes("..")) return { ok: false, error: "bad_url" };
  // vóór het parsen: de URL-parser zou "..", "%2e" en "\" stilletjes herschrijven
  if (/%(2e|2f|5c|00|25)/i.test(raw)) return { ok: false, error: "bad_path" };
  let u: URL;
  try { u = new URL(raw); } catch { return { ok: false, error: "bad_url" }; }
  if (u.protocol !== "https:") return { ok: false, error: "bad_url" };
  if (u.hostname.toLowerCase() !== BINGRTV_HOST) return { ok: false, error: "bad_host" };
  if (u.username || u.password || u.port || u.search || u.hash || raw.includes("?") || raw.includes("#")) return { ok: false, error: "bad_path" };
  return cleanPath(u.pathname.replace(/^\//, ""), kind, true);
}

/** Een pad zoals het in de database staat (of uit een URL gehaald is) controleren. `encoded`: nog percent-gecodeerd. */
export function cleanPath(p: unknown, kind: MediaKind, encoded = false): PathResult {
  if (typeof p !== "string" || !p) return { ok: false, error: "bad_path" };
  let path = p;
  if (encoded) { try { path = decodeURIComponent(p); } catch { return { ok: false, error: "bad_path" }; } }
  if (!path || path.length > MAX_PATH || path.startsWith("/") || path.endsWith("/") || path.includes("\\") || path.includes("..") ||
    /[\u0000-\u001f\u007f]/.test(path) || path !== path.normalize("NFC")) return { ok: false, error: "bad_path" };
  const segs = path.split("/");
  if (!segs.every((s) => SEGMENT.test(s) && !s.endsWith(".") && !s.endsWith(" "))) return { ok: false, error: "bad_path" };
  const last = segs[segs.length - 1];
  const dot = last.lastIndexOf(".");
  const ext = dot > 0 ? last.slice(dot + 1).toLowerCase() : "";
  const allowed: readonly string[] = kind === "video" ? VIDEO_EXT : COVER_EXT;
  if (!allowed.includes(ext)) return { ok: false, error: "bad_extension" };
  return { ok: true, path };
}

/** Het bestand zonder handtekening, als volledige URL (voor het beheer; alleen het pad, geen geheimen). */
export const plainUrl = (path: string) => `${BINGRTV_BASE}/${path.split("/").map(encodeURIComponent).join("/")}`;

const hex = (b: ArrayBuffer) => [...new Uint8Array(b)].map((x) => x.toString(16).padStart(2, "0")).join("");

/** HMAC-SHA256(sleutel, pad + "|" + verloop) als kleine hex. */
export async function signature(key: string, path: string, exp: number): Promise<string> {
  if (typeof key !== "string" || key.length < MIN_KEY) throw new Error("bingrtv_key_missing");
  if (!Number.isInteger(exp) || exp <= 0) throw new Error("bad_exp");
  const k = await crypto.subtle.importKey("raw", enc.encode(key), { name: "HMAC", hash: "SHA-256" }, false, ["sign"]);
  return hex(await crypto.subtle.sign("HMAC", k, enc.encode(`${path}|${exp}`)));
}

/** Ondertekende link naar play.php. `exp` = unix-seconden. */
export async function signedUrl(key: string, path: string, exp: number): Promise<string> {
  return `${BINGRTV_BASE}/play.php?f=${encodeURIComponent(path)}&e=${exp}&s=${await signature(key, path, exp)}`;
}

/** Verlooptijd (unix-seconden) voor een link die `ttl` seconden geldig is. */
export const expiry = (nowMs: number, ttl: number) => Math.floor(nowMs / 1000) + ttl;

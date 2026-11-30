// Trakt-koppeling in de account-sync (state-section `connections`, docs/ACCOUNT.md "Alle overige gegevens via het account" en
// "Trakt-koppeling: bescherming tegen verouderde tokens"). Pure logica, getest in trakt_state_test.ts.
//
// Een Trakt-refreshtoken is eenmalig: wie ververst, maakt het oude token ongeldig. Schrijft een apparaat met een achterstand
// (iPhone, Apple TV, web, Android) daarna zijn oude `connections` terug, dan staat er in het account een token dat Trakt
// weigert (invalid_grant) en loggen alle apparaten stilletjes uit bij Trakt. Daarom wint bij `put_state` voor `connections`
// niet de laatste schrijver, maar het token dat het LAATST is uitgegeven: `trakt.expiresAt` komt van Trakt zelf
// (created_at + expires_in), dus de klok van het apparaat doet er niet toe.
//
// Alleen voor Trakt; `opensubtitles` en de rest van het document volgen de aanvraag (nieuwste updatedAt wint zoals voorheen).

// deno-lint-ignore no-explicit-any
type Obj = Record<string, any>;
const isObj = (v: unknown): v is Obj => !!v && typeof v === "object" && !Array.isArray(v);
const ms = (v: unknown) => { const t = Date.parse(String(v ?? "")); return Number.isFinite(t) ? t : NaN; };

/** Waarom het opgeslagen token is blijven staan (voor de teller en het antwoord); null = de aanvraag is gevolgd. */
export type Kept = "trakt_token" | "trakt_clear" | "trakt_missing" | null;

/** Een bruikbaar Trakt-object: een refreshtoken en een geldige `expiresAt`. */
export function validTrakt(t: unknown): t is Obj {
  return isObj(t) && typeof t.refreshToken === "string" && t.refreshToken.length > 0 && Number.isFinite(ms(t.expiresAt));
}

/**
 * Voeg het opgeslagen `connections`-document samen met het binnenkomende (alleen het Trakt-deel kan het opgeslagene behouden).
 * - nieuwer token (later `expiresAt`) wint, ook als het binnenkomende document een nieuwere `updatedAt` heeft;
 * - een binnenkomend Trakt zonder geldig token (ontbrekend sleutelveld, kapotte `expiresAt`) overschrijft nooit een geldig token;
 * - `trakt: null` (bewust uitloggen) wint alleen als het document niet ouder is dan het opgeslagene (`updatedAt`); een oud
 *   apparaat dat nooit was ingelogd kan het account dus niet loskoppelen;
 * - is er niets om te beschermen (geen opgeslagen token, geen geldig document), dan komt de aanvraag ongewijzigd door.
 */
export function mergeConnections(stored: unknown, incoming: unknown): { data: unknown; kept: Kept } {
  if (!isObj(incoming) || !isObj(stored) || !validTrakt(stored.trakt)) return { data: incoming, kept: null };
  const st = stored.trakt as Obj;
  const hasKey = Object.prototype.hasOwnProperty.call(incoming, "trakt");
  const it = incoming.trakt;
  let keep: Kept = null;
  if (!hasKey || it === undefined) keep = "trakt_missing";
  else if (it === null) {
    const a = ms(incoming.updatedAt), b = ms(stored.updatedAt);
    if (Number.isFinite(a) && Number.isFinite(b) && a < b) keep = "trakt_clear";
  } else if (!validTrakt(it)) keep = "trakt_missing";
  else if (ms(st.expiresAt) > ms(it.expiresAt)) keep = "trakt_token";
  if (!keep) return { data: incoming, kept: null };
  const out: Obj = { ...incoming, trakt: st };
  const a = ms(incoming.updatedAt), b = ms(stored.updatedAt);
  if (Number.isFinite(b) && !(Number.isFinite(a) && a >= b)) out.updatedAt = stored.updatedAt;
  return { data: out, kept: keep };
}

/** Is `connections` bij deze aanvraag een Trakt-wissel (token weg of ander token)? Alleen voor de tellers; nooit tokens loggen. */
export function traktChange(stored: unknown, merged: unknown): "cleared" | "replaced" | "linked" | null {
  const had = isObj(stored) && validTrakt(stored.trakt), has = isObj(merged) && validTrakt(merged.trakt);
  if (had && !has) return "cleared";
  if (!had && has) return "linked";
  if (had && has && (stored as Obj).trakt.refreshToken !== (merged as Obj).trakt.refreshToken) return "replaced";
  return null;
}

/** Tellers die de server bijhoudt (en de apps mogen melden). Nooit tokens, accounts of namen: alleen soort + platform. */
export const TRAKT_EVENTS_SERVER = [
  "conn_put", "conn_kept_token", "conn_kept_clear", "conn_kept_missing", "conn_linked", "conn_cleared", "conn_replaced", "conn_conflict",
  "config_trakt_denied", "config_trakt_unknown",
] as const;
export const TRAKT_EVENTS_CLIENT = [
  "refresh_ok", "refresh_invalid_grant", "refresh_failed", "reauth_required", "adopted_server_token", "queue_flush_ok",
  "queue_flush_failed", "queue_skipped_no_entitlement", "queue_skipped_no_token", "token_missing",
] as const;
export const TRAKT_EVENTS = [...TRAKT_EVENTS_SERVER, ...TRAKT_EVENTS_CLIENT] as readonly string[];
export const TRAKT_PLATFORMS = ["ios", "ipados", "tvos", "macos", "android", "androidtv", "web", "windows", "webos", "tizen", "unknown"] as const;

export function clientEvent(v: unknown): string | null {
  const s = String(v ?? "");
  return (TRAKT_EVENTS_CLIENT as readonly string[]).includes(s) ? s : null;
}
export function counterPlatform(v: unknown): string {
  const s = String(v ?? "").trim().toLowerCase();
  return (TRAKT_PLATFORMS as readonly string[]).includes(s) ? s : "unknown";
}

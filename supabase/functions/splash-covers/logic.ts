// Bingr splash-covers (build 211): pure logica. De populairste films en series van de week (TMDB-trending) als 10 + 10
// covers voor de splash en het inlogscherm van de apps. Geen persoonsgegevens, geen sleutel in het antwoord.
export const IMG = "https://image.tmdb.org/t/p/w500";
export type Cover = { id: number; title: string; poster: string };
export type Covers = { ok: true; week: string; movies: Cover[]; tv: Cover[] };

/** TMDB-trendinglijst -> maximaal `max` covers (alleen titels met een poster, geen dubbele). */
export function toCovers(json: unknown, kind: "movie" | "tv", max = 10): Cover[] {
  const res = (json as { results?: unknown })?.results;
  if (!Array.isArray(res)) return [];
  const out: Cover[] = [], seen = new Set<number>();
  for (const r of res as Record<string, unknown>[]) {
    const id = Number(r?.id), p = r?.poster_path;
    if (!Number.isInteger(id) || id <= 0 || seen.has(id)) continue;
    if (typeof p !== "string" || !/^\/[A-Za-z0-9_-]{5,60}\.(jpg|png|webp)$/.test(p)) continue;
    if (r?.adult === true) continue;
    const t = String((kind === "tv" ? r?.name : r?.title) ?? "").trim().slice(0, 120);
    if (!t) continue;
    seen.add(id);
    out.push({ id, title: t, poster: IMG + p });
    if (out.length >= max) break;
  }
  return out;
}

/** ISO-week-achtig label (jaar-week) voor de cache en de apps. */
export function weekOf(d: Date): string {
  const t = new Date(Date.UTC(d.getUTCFullYear(), d.getUTCMonth(), d.getUTCDate()));
  const day = t.getUTCDay() || 7;
  t.setUTCDate(t.getUTCDate() + 4 - day);
  const y0 = new Date(Date.UTC(t.getUTCFullYear(), 0, 1));
  const w = Math.ceil(((t.getTime() - y0.getTime()) / 86400000 + 1) / 7);
  return `${t.getUTCFullYear()}-W${String(w).padStart(2, "0")}`;
}

/** Antwoord alleen geldig met genoeg covers (de apps vallen anders terug op wat ze al hebben). */
export function build(movies: Cover[], tv: Cover[], now: Date): Covers | null {
  if (movies.length + tv.length < 6) return null;
  return { ok: true, week: weekOf(now), movies, tv };
}

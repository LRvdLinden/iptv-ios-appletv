// Build 235: CORS beperkt tot de eigen sites in plaats van "*" (functies device-auth en push). Toegestaan: https://bingr.online
// en www., track., support. en beheer. daarvan, localhost (ontwikkelen) en de oorsprong "null" (de Apple-schil van BingrTrack laadt
// web/ uit de bundel via file://, en stuurt daardoor `Origin: null`). De native apps en de planning (pg_cron/pg_net) sturen
// helemaal geen Origin-header: voor hen verandert er niets (CORS is alleen iets tussen browser en server).
// Extra origins (komma's) via BINGR_CORS_EXTRA, bv. een nieuwe testsite. De antwoorden krijgen `Vary: Origin`.
// Het is geen vervanging voor inloggen: de functies eisen een Bearer-token (geen cookies), dit houdt alleen vreemde websites
// van het lezen van antwoorden af.
const SITES = /^https:\/\/((www|track|support|beheer)\.)?bingr\.online$/;
const LOCAL = /^http:\/\/(localhost|127\.0\.0\.1)(:\d+)?$/;

export function originAllowed(origin: string | null | undefined, extra: string[] = []): boolean {
  if (!origin) return false;
  return origin === "null" || SITES.test(origin) || LOCAL.test(origin) || extra.includes(origin);
}

export function extraOrigins(env: string | undefined): string[] {
  return (env ?? "").split(",").map((s) => s.trim()).filter((s) => /^https?:\/\/[^/\s*]+$/.test(s));
}

/** Zet Access-Control-Allow-Origin (alleen voor een toegestane Origin) en Vary: Origin op een antwoord. */
export function applyCors(req: Request, res: Response, extra: string[] = []): Response {
  const origin = req.headers.get("Origin");
  const headers = new Headers(res.headers);
  headers.delete("Access-Control-Allow-Origin");
  if (originAllowed(origin, extra)) headers.set("Access-Control-Allow-Origin", origin!);
  headers.append("Vary", "Origin");
  return new Response(res.body, { status: res.status, statusText: res.statusText, headers });
}

// Build 235 (SSRF): aanvragen naar de OpenSubtitles-API (osApi in index.ts) volgen doorverwijzingen niet meer automatisch
// (`redirect: "follow"` stuurde de kopregel Api-Key mee naar élke host waar een antwoord naartoe wees). Nu gaat elke aanvraag met
// `redirect: "manual"`, en een doorverwijzing wordt alleen gevolgd als de nieuwe bestemming opnieuw aan dezelfde regels voldoet
// als de eerste (https, een vaste host uit OS_HOSTS, standaardpoort, geen gebruikersinfo, pad /api/v1/<toegestaan>), maximaal
// 3 stappen. Alles anders = geen vervolg (de app krijgt 502 redirect_not_allowed). Het Api-Key en het token van de gebruiker gaan dus
// nooit naar een andere host.
//
// Peer-IP na het verbinden: de fetch van Deno laat het IP van de verbinding niet zien, dus controleren kan daar niet; de hosts
// zijn vast (api.opensubtitles.com en vip-api.opensubtitles.com), zodat alleen de openbare DNS-antwoorden van die namen gelden.
// De algemene proxy (afspelen) controleert DNS vlak voor de verbinding en kan met BINGR_PROXY_PIN_IP=1 verbinden met een vast,
// goedgekeurd IP (pinned.ts; dan is het peer-IP per definitie het gecontroleerde adres). Die variant staat bewust uit: op 27-10
// braken er IPTV-servers op.
export const OS_HOSTS = new Set(["api.opensubtitles.com", "vip-api.opensubtitles.com"]);
export const OS_PATHS = /^\/(login|logout|subtitles|download|infos\/user)$/;
export const OS_MAX_HOPS = 3;

/** Mag een aanvraag naar dit adres (begin of doorverwijzing)? */
export function osTargetAllowed(u: URL, hosts: Set<string> = OS_HOSTS): boolean {
  if (u.protocol !== "https:" || u.username || u.password || u.port) return false;
  if (!hosts.has(u.hostname.toLowerCase())) return false;
  const m = /^\/api\/v1(\/.*)$/.exec(u.pathname);
  return !!m && OS_PATHS.test(m[1]);
}

export type OsInit = { method: string; headers: Record<string, string>; body?: string; signal?: AbortSignal };
export type OsResult = { res: Response } | { error: "redirect_not_allowed" | "too_many_redirects" };

/**
 * Voert de aanvraag uit en volgt doorverwijzingen zelf volgens de regels hierboven. 301/302/303 op een POST wordt een GET zonder
 * body (zoals browsers); 307/308 behouden methode en body. `hosts` en `fetchFn` zijn om te testen.
 */
export async function osFetch(fetchFn: typeof fetch, first: URL, init: OsInit, hosts: Set<string> = OS_HOSTS, maxHops = OS_MAX_HOPS): Promise<OsResult> {
  let url = first, method = init.method, body = init.body;
  for (let hop = 0; hop <= maxHops; hop++) {
    if (!osTargetAllowed(url, hosts)) return { error: "redirect_not_allowed" };
    const res = await fetchFn(url, { method, headers: init.headers, body, signal: init.signal, redirect: "manual" });
    const loc = res.headers.get("location");
    if (res.status < 300 || res.status >= 400 || !loc) return { res };
    await res.body?.cancel();
    let next: URL;
    try { next = new URL(loc, url); } catch { return { error: "redirect_not_allowed" }; }
    if (!osTargetAllowed(next, hosts)) return { error: "redirect_not_allowed" };
    if ((res.status === 301 || res.status === 302 || res.status === 303) && method !== "GET" && method !== "HEAD") { method = "GET"; body = undefined; }
    url = next;
  }
  return { error: "too_many_redirects" };
}

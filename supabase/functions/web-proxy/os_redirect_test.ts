// Build 235: SSRF-afwijzing bij doorverwijzingen van de OpenSubtitles-API. Integratietest met twee echte lokale servers
// (127.0.0.1, poort door het systeem gekozen): "api.opensubtitles.com" en een "binnenhost" die alles registreert wat er binnenkomt.
// De fetch wordt omgeleid naar die servers op basis van de hostnaam, zodat de echte fetch-logica (redirect "manual", kopregels) draait.
import { assert, assertEquals } from "jsr:@std/assert@1";
import { OS_HOSTS, osFetch, osTargetAllowed } from "./os_redirect.ts";

Deno.test("osTargetAllowed: alleen https, vaste host, standaardpoort, geen gebruikersinfo, toegestaan pad", () => {
  for (const ok of ["https://api.opensubtitles.com/api/v1/subtitles?query=x", "https://vip-api.opensubtitles.com/api/v1/login", "https://API.opensubtitles.com/api/v1/infos/user"]) {
    assert(osTargetAllowed(new URL(ok)), ok);
  }
  for (const bad of [
    "http://api.opensubtitles.com/api/v1/login", "https://api.opensubtitles.com:8443/api/v1/login", "https://user:pw@api.opensubtitles.com/api/v1/login",
    "https://api.opensubtitles.com/api/v1/admin", "https://api.opensubtitles.com/login", "https://api.opensubtitles.com/api/v1/login/extra",
    "https://www.opensubtitles.com/api/v1/login", "https://api.opensubtitles.com.evil.example/api/v1/login", "https://evil.example/api/v1/login",
    "https://169.254.169.254/api/v1/login", "https://localhost/api/v1/login", "ftp://api.opensubtitles.com/api/v1/login", "https://api.opensubtitles.com/api/v1/../admin",
  ]) assert(!osTargetAllowed(new URL(bad)), bad);
});

type Seen = { host: string; path: string; apiKey: string | null; auth: string | null; method: string; body: string };
function servers() {
  const seen: Seen[] = [];
  let redirect: (path: string) => { status: number; location: string } | null = () => null;
  const mk = (host: string) => Deno.serve({ hostname: "127.0.0.1", port: 0, onListen: () => {} }, async (req) => {
    const u = new URL(req.url);
    seen.push({ host, path: u.pathname + u.search, apiKey: req.headers.get("api-key"), auth: req.headers.get("authorization"), method: req.method, body: await req.text() });
    const r = host === "api.opensubtitles.com" ? redirect(u.pathname) : null;
    return r ? new Response(null, { status: r.status, headers: { location: r.location } }) : new Response('{"ok":true}', { headers: { "content-type": "application/json" } });
  });
  const api = mk("api.opensubtitles.com"), evil = mk("evil.example"), vip = mk("vip-api.opensubtitles.com");
  const ports: Record<string, number> = { "api.opensubtitles.com": api.addr.port, "evil.example": evil.addr.port, "vip-api.opensubtitles.com": vip.addr.port, "169.254.169.254": evil.addr.port, "localhost": evil.addr.port };
  // routeert op hostnaam naar de lokale server; de kopregels en `redirect` van de aanroeper blijven gelden
  const fetchFn = ((input: URL | string, init?: RequestInit) => {
    const u = new URL(String(input));
    return fetch(`http://127.0.0.1:${ports[u.hostname]}${u.pathname}${u.search}`, { ...init, headers: { ...(init?.headers as Record<string, string>) } });
  }) as typeof fetch;
  return { seen, fetchFn, setRedirect: (f: typeof redirect) => { redirect = f; }, close: async () => { await api.shutdown(); await evil.shutdown(); await vip.shutdown(); } };
}
const H = { "Api-Key": "GEHEIM-API-KEY", "Authorization": "Bearer GEBRUIKERSTOKEN" };
const first = () => new URL("https://api.opensubtitles.com/api/v1/subtitles?query=x");

Deno.test("geen doorverwijzing: gewoon antwoord, Api-Key alleen naar de OpenSubtitles-host", async () => {
  const s = servers();
  try {
    const r = await osFetch(s.fetchFn, first(), { method: "GET", headers: H });
    assert("res" in r); assertEquals(r.res.status, 200); await r.res.text();
    assertEquals(s.seen.map((x) => [x.host, x.apiKey]), [["api.opensubtitles.com", "GEHEIM-API-KEY"]]);
  } finally { await s.close(); }
});

Deno.test("doorverwijzing naar een vreemde, interne of onveilige bestemming wordt NIET gevolgd en lekt niets", async () => {
  const s = servers();
  try {
    for (const loc of ["https://evil.example/api/v1/subtitles", "http://169.254.169.254/latest/meta-data", "https://169.254.169.254/api/v1/login", "http://localhost/api/v1/login",
      "https://api.opensubtitles.com:8443/api/v1/login", "https://user:pw@api.opensubtitles.com/api/v1/login", "http://api.opensubtitles.com/api/v1/login",
      "https://api.opensubtitles.com.evil.example/api/v1/login", "file:///etc/passwd", "https://api.opensubtitles.com/andere/pad", "//evil.example/api/v1/subtitles"]) {
      s.setRedirect(() => ({ status: 302, location: loc }));
      const r = await osFetch(s.fetchFn, first(), { method: "GET", headers: H });
      assertEquals(r, { error: "redirect_not_allowed" }, loc);
    }
    assert(s.seen.every((x) => x.host === "api.opensubtitles.com"), "alleen de eerste host werd aangeroepen: " + JSON.stringify(s.seen.map((x) => x.host)));
  } finally { await s.close(); }
});

Deno.test("een doorverwijzing binnen de toegestane hosts wordt wel gevolgd (max. 3 stappen), POST wordt GET bij 302 en blijft POST bij 307", async () => {
  const s = servers();
  try {
    s.setRedirect((p) => p === "/api/v1/subtitles" ? { status: 302, location: "https://vip-api.opensubtitles.com/api/v1/subtitles?q=2" } : null);
    const r = await osFetch(s.fetchFn, first(), { method: "POST", headers: H, body: '{"a":1}' });
    assert("res" in r); await r.res.text();
    assertEquals(s.seen.map((x) => [x.host, x.method, x.body]), [["api.opensubtitles.com", "POST", '{"a":1}'], ["vip-api.opensubtitles.com", "GET", ""]]);
    assertEquals(s.seen[1].apiKey, "GEHEIM-API-KEY"); // dezelfde partij, dus mag
    s.seen.length = 0;
    s.setRedirect((p) => p === "/api/v1/subtitles" ? { status: 307, location: "/api/v1/download" } : null);
    const r2 = await osFetch(s.fetchFn, first(), { method: "POST", headers: H, body: '{"a":2}' });
    assert("res" in r2); await r2.res.text();
    assertEquals(s.seen.map((x) => [x.path.split("?")[0], x.method, x.body]), [["/api/v1/subtitles", "POST", '{"a":2}'], ["/api/v1/download", "POST", '{"a":2}']]);
  } finally { await s.close(); }
});

Deno.test("een eindeloze doorverwijzing stopt na 3 stappen", async () => {
  const s = servers();
  try {
    s.setRedirect(() => ({ status: 301, location: "https://api.opensubtitles.com/api/v1/subtitles" }));
    assertEquals(await osFetch(s.fetchFn, first(), { method: "GET", headers: H }), { error: "too_many_redirects" });
    assertEquals(s.seen.length, 4); // de eerste aanvraag plus 3 stappen
  } finally { await s.close(); }
});

Deno.test("een ongeldige begin-URL wordt niet eens aangeroepen", async () => {
  const s = servers();
  try {
    assertEquals(await osFetch(s.fetchFn, new URL("https://evil.example/api/v1/login"), { method: "GET", headers: H }), { error: "redirect_not_allowed" });
    assertEquals(s.seen.length, 0);
    assert(OS_HOSTS.has("api.opensubtitles.com"));
  } finally { await s.close(); }
});

// deno test --no-check supabase/functions/_shared/release_state_test.ts
// Stand van de App Store per platform voor de automatische releasemelding. Alleen verzonnen gegevens.
import { bothReady, buildNumber, fetchReleaseState, isReady, platformStates } from "./release_state.ts";

const eq = (a: unknown, b: unknown, m = "") => { if (JSON.stringify(a) !== JSON.stringify(b)) throw new Error(`${m}: ${JSON.stringify(a)} != ${JSON.stringify(b)}`); };
const ver = (id: string, platform: string, versionString: string, state: string, createdDate: string, key = "appStoreState") =>
  ({ id, attributes: { platform, versionString, [key]: state, createdDate } });

Deno.test("buildnummer: alleen positieve gehele getallen", () => {
  eq([buildNumber("218"), buildNumber(" 7 "), buildNumber(218), buildNumber("0"), buildNumber("2.1"), buildNumber(""), buildNumber(null)], [218, 7, 218, null, null, null, null]);
});
Deno.test("Ready: READY_FOR_SALE en READY_FOR_DISTRIBUTION, niets anders", () => {
  eq([isReady("READY_FOR_SALE"), isReady("READY_FOR_DISTRIBUTION"), isReady("IN_REVIEW"), isReady("PENDING_DEVELOPER_RELEASE"), isReady(null)], [true, true, false, false, false]);
});
Deno.test("platformStates: nieuwste versie en nieuwste Ready-versie per platform, macOS niet", () => {
  const r = platformStates([
    ver("a", "IOS", "1.1.5", "READY_FOR_SALE", "2026-11-20T10:00:00Z"),
    ver("b", "IOS", "1.1.6", "IN_REVIEW", "2026-12-01T10:00:00Z"),
    ver("c", "TV_OS", "1.1.6", "READY_FOR_DISTRIBUTION", "2026-12-01T11:00:00Z", "appVersionState"),
    ver("d", "MAC_OS", "1.1.6", "READY_FOR_SALE", "2026-12-01T12:00:00Z"),
  ]);
  eq(r.map((x) => x.platform), ["IOS", "TV_OS"]);
  eq(r[0], { platform: "IOS", latest: { version: "1.1.6", state: "IN_REVIEW" }, ready: { id: "a", version: "1.1.5", build: null } });
  eq(r[1], { platform: "TV_OS", latest: { version: "1.1.6", state: "READY_FOR_DISTRIBUTION" }, ready: { id: "c", version: "1.1.6", build: null } });
});
Deno.test("bothReady: alleen iOS = wachten, alleen tvOS = wachten, beide = melden", () => {
  const st = (ios: [string, number | null] | null, tv: [string, number | null] | null) => [
    { platform: "IOS", latest: null, ready: ios && { id: "i", version: ios[0], build: ios[1] } },
    { platform: "TV_OS", latest: null, ready: tv && { id: "t", version: tv[0], build: tv[1] } }] as Parameters<typeof bothReady>[0];
  eq(bothReady(st(["1.1.6", 218], null)), { ready: null, waiting: "tvos" }, "alleen iOS");
  eq(bothReady(st(null, ["1.1.6", 218])), { ready: null, waiting: "ios" }, "alleen tvOS");
  eq(bothReady(st(null, null)), { ready: null, waiting: "geen_van_beide" });
  eq(bothReady(st(["1.1.6", 218], ["1.1.5", 218])), { ready: null, waiting: "versie_verschilt" });
  eq(bothReady(st(["1.1.6", 218], ["1.1.6", 217])), { ready: null, waiting: "build_verschilt" });
  eq(bothReady(st(["1.1.6", null], ["1.1.6", 218])), { ready: null, waiting: "build_onbekend" });
  eq(bothReady(st(["1.1.6", 218], ["1.1.6", 218])), { ready: { version: "1.1.6", build: 218 }, waiting: null }, "beide");
});
Deno.test("fetchReleaseState: haalt het buildnummer per Ready-versie op", async () => {
  const calls: string[] = [];
  const get = (path: string) => {
    calls.push(path);
    if (path.endsWith("/appStoreVersions")) return Promise.resolve({ status: 200, json: { data: [
      ver("i1", "IOS", "1.1.6", "READY_FOR_SALE", "2026-12-02T10:00:00Z"), ver("t1", "TV_OS", "1.1.6", "READY_FOR_SALE", "2026-12-02T10:00:00Z")] } });
    return Promise.resolve({ status: 200, json: { data: { attributes: { version: "218" } } } });
  };
  const r = await fetchReleaseState(get, "123", new Date("2026-12-02T12:00:00Z"));
  eq("error" in r, false);
  if ("error" in r) return;
  eq([r.ready, r.waiting, r.at], [{ version: "1.1.6", build: 218 }, null, "2026-12-02T12:00:00.000Z"]);
  eq(calls, ["/v1/apps/123/appStoreVersions", "/v1/appStoreVersions/i1/build", "/v1/appStoreVersions/t1/build"]);
});
Deno.test("fetchReleaseState: een fout van Apple geeft een foutcode, geen halve stand", async () => {
  eq(await fetchReleaseState(() => Promise.resolve({ status: 403, json: null })), { configured: true, error: "asc_forbidden" });
  const get = (p: string) => Promise.resolve(p.endsWith("/appStoreVersions")
    ? { status: 200, json: { data: [ver("i1", "IOS", "1.1.6", "READY_FOR_SALE", "2026-12-02T10:00:00Z")] } } : { status: 500, json: null });
  eq(await fetchReleaseState(get), { configured: true, error: "asc_http" });
});

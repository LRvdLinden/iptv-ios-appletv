// deno test supabase/functions/_shared/apple_api_test.ts
// Inhaalronde van gemiste App Store Server Notifications (Get Notification History): URL, body, lezen van het antwoord,
// pagina's en fouten per omgeving. Met een zelfgemaakte sleutel en een neppe fetch; nooit echte gegevens of netwerk.
import { catchUp, historyBody, historyUrl, HISTORY_DAYS, MAX_NOTIFICATIONS, parseHistory } from "./apple_api.ts";
import type { AscConfig } from "./asc.ts";

const eq = (a: unknown, b: unknown, m = "") => { if (JSON.stringify(a) !== JSON.stringify(b)) throw new Error(`${m} ${JSON.stringify(a)} != ${JSON.stringify(b)}`); };
const NOW = Date.UTC(2026, 11, 2, 8, 0, 0);

async function cfg(): Promise<AscConfig> {
  const k = await crypto.subtle.generateKey({ name: "ECDSA", namedCurve: "P-256" }, true, ["sign", "verify"]);
  const der = new Uint8Array(await crypto.subtle.exportKey("pkcs8", k.privateKey));
  return { issuerId: "11111111-2222-3333-4444-555555555555", keyId: "ABCDE12345", vendor: "12345678", privateKey: btoa(String.fromCharCode(...der)), appSkus: [] };
}

Deno.test("historyBody en historyUrl", () => {
  eq(historyBody(NOW), { startDate: NOW - HISTORY_DAYS * 86_400_000, endDate: NOW, onlyFailures: true });
  eq(historyUrl("production", null), "https://api.storekit.itunes.apple.com/inApps/v1/notifications/history");
  eq(historyUrl("sandbox", "a/b+c="), "https://api.storekit-sandbox.itunes.apple.com/inApps/v1/notifications/history?paginationToken=a%2Fb%2Bc%3D");
});

Deno.test("parseHistory: alleen bruikbare signedPayloads; token alleen met hasMore", () => {
  const p = parseHistory({ notificationHistory: [{ signedPayload: "a.b.c" }, { signedPayload: 5 }, {}, null, { signedPayload: "" }], hasMore: true, paginationToken: "tok_1" });
  eq(p, { payloads: ["a.b.c"], hasMore: true, token: "tok_1" });
  eq(parseHistory({ notificationHistory: [], hasMore: true }).hasMore, false, "hasMore zonder token");
  eq(parseHistory({ hasMore: true, paginationToken: "bad token!" }).token, null, "ongeldig token");
  eq(parseHistory(null), { payloads: [], hasMore: false, token: null });
});

Deno.test("catchUp: niet ingesteld, doet niets", async () => {
  const r = await catchUp(null, () => Promise.reject(new Error("niet aanroepen")), () => Promise.reject(new Error("niet aanroepen")), NOW);
  eq(r, { configured: false, found: 0, processed: 0, duplicate: 0, failed: 0, errors: [] });
});

Deno.test("catchUp: pagina's, beide omgevingen, tellers, JWT met bid, een fout stopt de andere omgeving niet", async () => {
  const c = await cfg();
  const calls: { url: string; auth: string; body: unknown }[] = [];
  const f = (url: string, init: { method: string; headers: Record<string, string>; body: string }) => {
    calls.push({ url, auth: init.headers.Authorization, body: JSON.parse(init.body) });
    const sandbox = url.includes("sandbox");
    if (sandbox) return Promise.resolve({ status: 401, json: () => Promise.resolve({}) });
    const second = url.includes("paginationToken=T2");
    return Promise.resolve({ status: 200, json: () => Promise.resolve(second
      ? { notificationHistory: [{ signedPayload: "p3" }], hasMore: false }
      : { notificationHistory: [{ signedPayload: "p1" }, { signedPayload: "p2" }], hasMore: true, paginationToken: "T2" }) });
  };
  const seen: string[] = [];
  const proc = (s: string) => { seen.push(s); return Promise.resolve(s === "p2" ? { ok: true as const, result: "duplicate" } : s === "p3" ? { ok: false as const } : { ok: true as const, result: "refunded_free" }); };
  const r = await catchUp(c, proc, f, NOW);
  eq(seen, ["p1", "p2", "p3"]);
  eq(r, { configured: true, found: 3, processed: 1, duplicate: 1, failed: 1, errors: ["sandbox:http_401"] });
  eq(calls.length, 3, "2 pagina's production + 1 sandbox");
  const jwt = calls[0].auth.replace("Bearer ", "").split(".");
  const payload = JSON.parse(atob(jwt[1].replace(/-/g, "+").replace(/_/g, "/")));
  eq([payload.bid, payload.aud, payload.iss], ["nl.lrvdlinden.bingr", "appstoreconnect-v1", "11111111-2222-3333-4444-555555555555"]);
  eq((calls[0].body as { onlyFailures: boolean }).onlyFailures, true);
});

Deno.test("catchUp: begrensd aantal meldingen", async () => {
  const c = await cfg();
  const f = () => Promise.resolve({ status: 200, json: () => Promise.resolve({ notificationHistory: Array.from({ length: 300 }, (_, i) => ({ signedPayload: `p${i}` })), hasMore: true, paginationToken: "T" }) });
  const r = await catchUp(c, () => Promise.resolve({ ok: true as const, result: "x" }), f, NOW);
  eq(r.found, MAX_NOTIFICATIONS);
});

Deno.test("catchUp: netwerkfout wordt een fout, geen crash", async () => {
  const c = await cfg();
  const r = await catchUp(c, () => Promise.resolve({ ok: true as const, result: "x" }), () => Promise.reject(new Error("net")), NOW);
  eq(r.errors, ["production:network", "sandbox:network"]);
});

// Unittests voor _shared/fx_daily.ts (dagkoersen Apple-omzet), met een nep-fetch; geen netwerk.
import { fetchFxDay, fxUrl, parseFx, syncFx, type FxRow } from "./fx_daily.ts";

const canon = (v: unknown): string => JSON.stringify(v);
function assertEquals(a: unknown, b: unknown, msg = "") { if (canon(a) !== canon(b)) throw new Error(`${msg} verwacht ${canon(b)}, kreeg ${canon(a)}`); }
function assert(v: unknown, msg = ""): asserts v { if (!v) throw new Error(`niet waar: ${msg}`); }
const reply = (body: unknown, status = 200) => () => Promise.resolve(new Response(JSON.stringify(body), { status }));

Deno.test("fxUrl: gesorteerd, zonder EUR, ongeldig = null", () => {
  assertEquals(fxUrl("2026-11-03", ["USD", "GBP", "EUR", "USD"]), "https://api.frankfurter.app/2026-11-03?from=EUR&to=GBP,USD");
  assertEquals(fxUrl("3 nov", ["USD"]), null);
  assertEquals(fxUrl("2026-11-03", ["EUR"]), null);
  assertEquals(fxUrl("2026-11-03", ["usd", "US"]), null);
});

Deno.test("parseFx: EUR per 1 eenheid = 1 / koers, ongeldige koersen vallen weg", () => {
  const rows = parseFx("2026-11-03", ["USD", "JPY", "XXX"], { base: "EUR", rates: { USD: 1.25, JPY: 0, XXX: "x" } });
  assertEquals(rows, [{ date: "2026-11-03", currency: "USD", eur_per_unit: 0.8 }]);
  assertEquals(parseFx("2026-11-03", ["USD"], null), []);
  assertEquals(parseFx("2026-11-03", ["USD"], { rates: 5 }), []);
});

Deno.test("fetchFxDay: fouten geven een lege lijst, nooit een uitzondering", async () => {
  assertEquals((await fetchFxDay(reply({ rates: { USD: 2 } }), "2026-11-03", ["USD"])).length, 1);
  assertEquals(await fetchFxDay(reply({}, 500), "2026-11-03", ["USD"]), []);
  assertEquals(await fetchFxDay(() => Promise.reject(new Error("net")), "2026-11-03", ["USD"]), []);
  assertEquals(await fetchFxDay(() => Promise.resolve(new Response("geen json")), "2026-11-03", ["USD"]), []);
  assertEquals(await fetchFxDay(reply({ rates: { USD: 2 } }), "ongeldig", ["USD"]), []);
});

Deno.test("syncFx: slaat op wat lukt, telt mislukte dagen, respecteert het maximum", async () => {
  const saved: FxRow[] = [];
  const fetcher = (u: string) => Promise.resolve(u.includes("2026-11-02") ? new Response("", { status: 503 }) : new Response(JSON.stringify({ rates: { USD: 2 } })));
  const missing = [{ date: "2026-11-03", currencies: ["USD"] }, { date: "2026-11-02", currencies: ["USD"] }, { date: "2026-11-01", currencies: ["USD"] }];
  const r = await syncFx(missing, fetcher, (rows) => { saved.push(...rows); return Promise.resolve(); }, 2);
  assertEquals(r, { days: 2, stored: 1, failed: 1 });
  assertEquals(saved, [{ date: "2026-11-03", currency: "USD", eur_per_unit: 0.5 }]);
  const bad = await syncFx(missing.slice(0, 1), fetcher, () => Promise.reject(new Error("db")), 5);
  assert(bad.failed === 1 && bad.stored === 0, "opslagfout telt als mislukt");
});

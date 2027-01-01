import { assertEquals } from "jsr:@std/assert@1";
import { applyCors, extraOrigins, originAllowed } from "./cors.ts";

Deno.test("originAllowed: eigen sites, localhost en de file://-schil; de rest niet", () => {
  for (const o of ["https://bingr.online", "https://www.bingr.online", "https://track.bingr.online", "https://support.bingr.online", "https://beheer.bingr.online",
    "http://localhost", "http://localhost:5173", "http://127.0.0.1:8080", "null"]) assertEquals(originAllowed(o), true, o);
  for (const o of ["https://evil.example", "https://bingr.online.evil.example", "https://evilbingr.online", "http://bingr.online", "https://x.y.bingr.online",
    "https://bingr.online:8443", "http://localhost.evil.example", "", null, undefined, "*"]) assertEquals(originAllowed(o as string), false, String(o));
  assertEquals(originAllowed("https://test.example", ["https://test.example"]), true);
});

Deno.test("extraOrigins: alleen geldige origins zonder pad of jokertekens", () => {
  assertEquals(extraOrigins("https://a.example, http://b.example:3000 ,*,https://c.example/pad,,x"), ["https://a.example", "http://b.example:3000"]);
  assertEquals(extraOrigins(undefined), []);
});

Deno.test("applyCors: Origin terug voor toegestaan, niets voor vreemd of zonder Origin, Vary altijd", async () => {
  const mk = (origin?: string) => new Request("https://x.example/f", { headers: origin ? { Origin: origin } : {} });
  const res = () => new Response("{}", { status: 403, headers: { "Access-Control-Allow-Origin": "*", "Content-Type": "application/json", Vary: "Accept" } });
  const ok = applyCors(mk("https://bingr.online"), res());
  assertEquals([ok.status, ok.headers.get("Access-Control-Allow-Origin"), ok.headers.get("Content-Type")], [403, "https://bingr.online", "application/json"]);
  assertEquals(ok.headers.get("Vary"), "Accept, Origin");
  assertEquals(await ok.text(), "{}");
  assertEquals(applyCors(mk("https://evil.example"), res()).headers.get("Access-Control-Allow-Origin"), null);
  assertEquals(applyCors(mk(), res()).headers.get("Access-Control-Allow-Origin"), null);
  assertEquals(applyCors(mk("null"), res()).headers.get("Access-Control-Allow-Origin"), "null");
});

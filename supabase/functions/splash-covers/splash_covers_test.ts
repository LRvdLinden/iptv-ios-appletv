import { build, IMG, toCovers, weekOf } from "./logic.ts";
const eq = (a: unknown, b: unknown, m: string) => { if (JSON.stringify(a) !== JSON.stringify(b)) throw new Error(`${m}: ${JSON.stringify(a)} != ${JSON.stringify(b)}`); };
const mk = (n: number, k: "title" | "name") => Array.from({ length: n }, (_, i) => ({ id: i + 1, [k]: `T${i + 1}`, poster_path: `/abcde${i}.jpg` }));

Deno.test("maximaal 10, alleen met poster, geen dubbele of adult", () => {
  const r = { results: [...mk(14, "title"), { id: 1, title: "dubbel", poster_path: "/zzzzzz.jpg" }, { id: 99, title: "x", poster_path: null }, { id: 98, title: "adult", adult: true, poster_path: "/qqqqqq.jpg" }] };
  const c = toCovers(r, "movie");
  eq(c.length, 10, "aantal"); eq(c[0], { id: 1, title: "T1", poster: IMG + "/abcde0.jpg" }, "eerste");
  eq(toCovers({ results: [{ id: 5, title: "x", poster_path: "/zz.jpg" }] }, "movie"), [], "ongeldig pad");
  eq(toCovers({ results: [{ id: 99, title: "x", poster_path: null }] }, "movie"), [], "zonder poster");
});
Deno.test("series gebruiken name, rommel geeft leeg", () => {
  eq(toCovers({ results: mk(2, "name") }, "tv").map((c) => c.title), ["T1", "T2"], "namen");
  eq(toCovers(null, "tv"), [], "null"); eq(toCovers({ results: "x" }, "tv"), [], "geen lijst");
  eq(toCovers({ results: [{ id: 1, name: "  ", poster_path: "/abcde.jpg" }] }, "tv"), [], "lege titel");
});
Deno.test("week en bouwen", () => {
  eq(weekOf(new Date("2026-12-01T10:00:00Z")), "2026-W49", "week");
  eq(build(toCovers({ results: mk(2, "title") }, "movie"), [], new Date()), null, "te weinig");
  eq(build(toCovers({ results: mk(10, "title") }, "movie"), toCovers({ results: mk(10, "name") }, "tv"), new Date("2026-12-01T10:00:00Z"))?.tv.length, 10, "tien tv");
});

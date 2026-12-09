// deno test supabase/functions/bingrtv/bingrtv_test.ts — zonder netwerk of database. De sleutel is een testwaarde.
import { cleanPath, expiry, LINK_TTL, parseMediaUrl, plainUrl, signature, signedUrl } from "../_shared/bingrtv.ts";
import { cleanDevice, type ItemRow2, listView, listViewV2, parseEvent, type SeriesRow, shareTarget, shareView } from "./logic.ts";
function eq(a: unknown, b: unknown, msg = "") {
  const x = JSON.stringify(a), y = JSON.stringify(b);
  if (x !== y) throw new Error(`${msg} verwacht ${y}, kreeg ${x}`);
}
const KEY = "0123456789abcdef".repeat(4);
const H = "https://bingrtv.bingr.online/";

Deno.test("handtekening: gelijk aan een met de hand berekende waarde (python hmac)", async () => {
  // python3: hmac.new(KEY.encode(), (pad + "|" + str(e)).encode(), sha256).hexdigest()
  eq(await signature(KEY, "noorse-kerst-lodge-4k/Cozy_Christmas_Cabin_3u_4K.mp4", 1792152000), "f9e4a685634105d5f0b529226ddf7f09f673065a6c0428686c2b2786db2746af");
  eq(await signature(KEY, "film één/Café 4K.mp4", 1792173600), "78a283f3da6e853e81244be46ca8f60c307f536881d0747e6c5fdb548f8aed02");
});

Deno.test("link: vorm, codering van het pad en verloop", async () => {
  const u = await signedUrl(KEY, "noorse-kerst-lodge-4k/Cozy_Christmas_Cabin_3u_4K.mp4", 1792152000);
  eq(u, "https://bingrtv.bingr.online/play.php?f=noorse-kerst-lodge-4k%2FCozy_Christmas_Cabin_3u_4K.mp4&e=1792152000&s=f9e4a685634105d5f0b529226ddf7f09f673065a6c0428686c2b2786db2746af");
  const v = new URL(await signedUrl(KEY, "film één/Café 4K.mp4", 1792173600));
  eq(v.searchParams.get("f"), "film één/Café 4K.mp4");
  eq(v.searchParams.get("s"), "78a283f3da6e853e81244be46ca8f60c307f536881d0747e6c5fdb548f8aed02");
  eq(expiry(Date.parse("2026-10-16T12:00:00Z"), LINK_TTL), 1792152000 + LINK_TTL);
  eq(LINK_TTL, 21600);
});

Deno.test("handtekening: korte sleutel of rare verlooptijd wordt geweigerd", async () => {
  for (const f of [() => signature("", "a.mp4", 1), () => signature("kort", "a.mp4", 1), () => signature(KEY, "a.mp4", 0), () => signature(KEY, "a.mp4", 1.5)]) {
    let failed = false;
    try { await f(); } catch { failed = true; }
    if (!failed) throw new Error("hoort te falen");
  }
});

Deno.test("URL -> pad: geldig", () => {
  eq(parseMediaUrl(H + "noorse-kerst-lodge-4k/Cozy_Christmas_Cabin_3u_4K.mp4", "video"), { ok: true, path: "noorse-kerst-lodge-4k/Cozy_Christmas_Cabin_3u_4K.mp4" });
  eq(parseMediaUrl("  " + H + "a/b.JPG ", "cover"), { ok: true, path: "a/b.JPG" });
  eq(parseMediaUrl("https://BINGRTV.bingr.online/a/b.webp", "cover"), { ok: true, path: "a/b.webp" });
  eq(parseMediaUrl(H + "film%20%C3%A9%C3%A9n/Caf%C3%A9%204K.mp4", "video"), { ok: true, path: "film één/Café 4K.mp4" });
  eq(parseMediaUrl(H + "los.mp4", "video"), { ok: true, path: "los.mp4" });
  eq(plainUrl("film één/Café 4K.mp4"), H + "film%20%C3%A9%C3%A9n/Caf%C3%A9%204K.mp4");
  eq(parseMediaUrl(plainUrl("film één/Café 4K.mp4"), "video"), { ok: true, path: "film één/Café 4K.mp4" });
});

Deno.test("URL -> pad: andere host, schema, gegevens en trucs", () => {
  const host = (u: string) => (parseMediaUrl(u, "video") as { error?: string }).error;
  eq(host("https://bingr.online/a.mp4"), "bad_host");
  eq(host("https://evil.example/bingrtv.bingr.online/a.mp4"), "bad_host");
  eq(host("https://bingrtv.bingr.online.evil.example/a.mp4"), "bad_host");
  eq(host("https://www.bingrtv.bingr.online/a.mp4"), "bad_host");
  eq(host("http://bingrtv.bingr.online/a.mp4"), "bad_url");
  eq(host("ftp://bingrtv.bingr.online/a.mp4"), "bad_url");
  eq(host("//bingrtv.bingr.online/a.mp4"), "bad_url");
  eq(host("a/b.mp4"), "bad_url");
  eq(host(""), "bad_url");
  eq(host("https://user:pw@bingrtv.bingr.online/a.mp4"), "bad_path");
  eq(host("https://bingrtv.bingr.online:8443/a.mp4"), "bad_path");
  eq(host("https://bingrtv.bingr.online/a.mp4?x=1"), "bad_path");
  eq(host("https://bingrtv.bingr.online/a.mp4#t=5"), "bad_path");
  eq(host("https://bingrtv.bingr.online/a.mp4?"), "bad_path");
  eq(host("https://bingrtv.bingr.online/play.php?f=a.mp4&e=1&s=2"), "bad_path");
  eq(host(null as unknown as string), "bad_url");
  eq(host(42 as unknown as string), "bad_url");
});

Deno.test("URL -> pad: ../, backslash, gecodeerde trucs, verborgen en vreemde bestanden", () => {
  const bad = (u: string, kind: "video" | "cover" = "video") => {
    const r = parseMediaUrl(u, kind);
    if (r.ok) throw new Error(`hoort te falen: ${u} -> ${r.path}`);
    return r.error;
  };
  bad(H + "../etc/passwd.mp4");
  bad(H + "a/../b.mp4");
  bad(H + "a/%2e%2e/b.mp4");
  bad(H + "a/%2E%2E/b.mp4");
  bad(H + "a%2Fb.mp4");
  bad(H + "a%5Cb.mp4");
  bad(H + "a\\b.mp4");
  bad(H + "a/b%00.mp4");
  bad(H + "a/%252e%252e/b.mp4");
  bad(H + "a//b.mp4");
  bad(H + "a/b.mp4/");
  bad(H + ".htaccess.mp4");
  bad(H + "a/.verborgen/b.mp4");
  bad(H + "a/b%0A.mp4");
  eq(bad(H + "a/b.php"), "bad_extension");
  eq(bad(H + "a/b.mp4.php"), "bad_extension");
  eq(bad(H + "a/b"), "bad_extension");
  eq(bad(H + "a/b.jpg"), "bad_extension");           // een cover is geen video
  eq(bad(H + "a/b.mp4", "cover"), "bad_extension");  // een video is geen cover
  eq(bad(H + "play.php"), "bad_extension");
  eq(bad(H + ""), "bad_path");
  eq(bad(H + "a/" + "x".repeat(300) + ".mp4"), "bad_path");
});

Deno.test("cleanPath: pad uit de database opnieuw controleren", () => {
  eq(cleanPath("a/b.mp4", "video"), { ok: true, path: "a/b.mp4" });
  eq(cleanPath("/a/b.mp4", "video").ok, false);
  eq(cleanPath("a/../b.mp4", "video").ok, false);
  eq(cleanPath("a/b.webp", "cover"), { ok: true, path: "a/b.webp" });
  eq(cleanPath(null, "video").ok, false);
});

Deno.test("parseEvent: geldig, afkappen en afwijzen", () => {
  const base = { action: "event", session: "AAAAAAAA-1111-4111-8111-111111111111", item: "bbbbbbbb-2222-4222-8222-222222222222", surface: "live", platform: "tvos", device: "Apple TV 4K (3e gen.)", seconds: 123.9 };
  eq(parseEvent(base), { session: "aaaaaaaa-1111-4111-8111-111111111111", item: "bbbbbbbb-2222-4222-8222-222222222222", surface: "live", platform: "tvos", device: "Apple TV 4K 3e gen.", seconds: 123 });
  eq(parseEvent({ ...base, seconds: 0 })?.seconds, 0);
  eq(parseEvent({ ...base, seconds: 9e9 })?.seconds, 86400);
  eq(parseEvent({ ...base, platform: "WEB", surface: "series" })?.platform, "web");
  eq(parseEvent({ ...base, device: undefined })?.device, null);
  eq(parseEvent({ ...base, device: "x".repeat(200) })?.device?.length, 40);
  for (const p of ["ios", "ipados", "tvos", "macos", "android", "androidtv", "web", "windows"]) eq(parseEvent({ ...base, platform: p })?.platform, p);
  for (const bad of [null, [], "x", {}, { ...base, session: "nope" }, { ...base, item: "1" }, { ...base, surface: "film" }, { ...base, surface: undefined },
    { ...base, platform: "tizen" }, { ...base, seconds: -1 }, { ...base, seconds: "5" }, { ...base, seconds: NaN }, { ...base, seconds: Infinity }, { ...base, seconds: null }]) {
    eq(parseEvent(bad), null, JSON.stringify(bad));
  }
});

Deno.test("cleanDevice: alleen letters, cijfers, spatie en , . - _", () => {
  eq(cleanDevice("iPhone 15 Pro, 256GB"), "iPhone 15 Pro, 256GB");
  eq(cleanDevice("<script>alert(1)</script>"), "scriptalert1script");
  eq(cleanDevice("Pixel_8-a.1"), "Pixel_8-a.1");
  eq(cleanDevice("  a   b  "), "a b");
  eq(cleanDevice("🙂🙂"), null);
  eq(cleanDevice(""), null);
  eq(cleanDevice(5), null);
  eq(cleanDevice("é".repeat(60))?.length, 40);
});

Deno.test("lijst: ondertekende links, verloop 6 uur, geen paden of sleutel in het antwoord", async () => {
  const now = Date.parse("2026-10-16T12:00:00Z");
  const rows = [
    { id: "00000000-0000-4000-8000-0000000000a1", title: "Een", description: null, video_path: "a/een_4k.mp4", cover_path: "a/een.jpg", video_hd_path: "a/een_1080.mp4", poster_path: "a/een_poster.jpg", sort: 10 },
    { id: "00000000-0000-4000-8000-0000000000a2", title: "Twee", description: "Tekst", video_path: "a/twee.mp4", cover_path: "a/twee.webp", video_hd_path: null, sort: 20 },
  ];
  const out = await listView(rows, KEY, now);
  eq(out.ok, true);
  eq(out.ttl, 21600);
  eq(out.items.map((i) => i.id), [rows[0].id, rows[1].id]);
  eq(out.items[0].description, "");
  eq(out.items[1].videoHd, null);
  eq(out.items[1].poster, null);
  eq(new URL(out.items[0].poster!).searchParams.get("f"), "a/een_poster.jpg");
  eq(new URL(out.items[0].poster!).searchParams.get("s"), await signature(KEY, "a/een_poster.jpg", 1792152000 + 21600));
  const exp = 1792152000 + 21600;
  for (const [i, row] of out.items.entries()) {
    for (const [field, path] of [["video", rows[i].video_path], ["cover", rows[i].cover_path]] as const) {
      const u = new URL(row[field]);
      eq(u.origin + u.pathname, "https://bingrtv.bingr.online/play.php");
      eq(u.searchParams.get("f"), path);
      eq(u.searchParams.get("e"), String(exp));
      eq(u.searchParams.get("s"), await signature(KEY, path, exp));
    }
  }
  eq(new URL(out.items[0].videoHd!).searchParams.get("f"), "a/een_1080.mp4");
  const text = JSON.stringify(out);
  if (text.includes(KEY) || text.includes("video_path") || text.includes("visible")) throw new Error("lekt intern veld of sleutel");
  eq(Object.keys(out.items[0]).sort(), ["cover", "description", "id", "poster", "sort", "title", "video", "videoHd"]);
});

Deno.test("share: titel, beschrijving en cover als link van 300 s, geen interne velden", async () => {
  const now = Date.parse("2026-10-16T12:00:00Z");
  const v = await shareView({ title: "Noorse Kerst", description: null, cover_path: "a/cover.jpg" }, KEY, now);
  eq(Object.keys(v).sort(), ["cover", "description", "ok", "title"]);
  eq([v.ok, v.title, v.description], [true, "Noorse Kerst", ""]);
  const u = new URL(v.cover);
  eq(u.origin + u.pathname, "https://bingrtv.bingr.online/play.php");
  eq(u.searchParams.get("f"), "a/cover.jpg");
  eq(u.searchParams.get("e"), String(1792152000 + 300));
  eq(u.searchParams.get("s"), await signature(KEY, "a/cover.jpg", 1792152000 + 300));
  if (JSON.stringify(v).includes(KEY) || JSON.stringify(v).includes("cover_path")) throw new Error("lekt intern veld of sleutel");
  eq((await shareView({ title: "T", description: "Tekst", cover_path: "c.png" }, KEY, now)).description, "Tekst");
});

// ---- build 228: series met afleveringen ----
const S1 = "00000000-0000-4000-8000-0000000000b1", S2 = "00000000-0000-4000-8000-0000000000b2", S3 = "00000000-0000-4000-8000-0000000000b3";
const row = (id: string, o: Partial<ItemRow2> = {}): ItemRow2 => ({
  id: "00000000-0000-4000-8000-0000000000" + id, title: "T" + id, description: null, video_path: `v/${id}.mp4`, cover_path: `v/${id}.jpg`, video_hd_path: null,
  poster_path: null, sort: 100, created_at: "2026-12-01T10:00:00Z", series_id: null, season: 1, episode: 1, show_live: true, show_series: true, ...o,
});
const ser = (id: string, o: Partial<SeriesRow> = {}): SeriesRow => ({
  id, title: "S" + id.slice(-2), description: null, cover_path: `s/${id.slice(-2)}.jpg`, poster_path: null, sort: 100, created_at: "2026-12-01T10:00:00Z", ...o,
});
const NOW = Date.parse("2026-10-16T12:00:00Z");

Deno.test("v2-lijst: vorm, ondertekende serielinks, losse video = inSeries zonder seriesId", async () => {
  const out = await listViewV2([row("01", { series_id: S1, season: 2, episode: 3, sort: 10 }), row("02")], [ser(S1, { poster_path: "s/b1_poster.jpg", description: "Tekst" })], KEY, NOW);
  eq(out.ok, true); eq(out.ttl, 21600);
  eq(Object.keys(out.items[0]).sort(), ["cover", "description", "episode", "id", "inSeries", "live", "poster", "season", "seriesId", "sort", "title", "video", "videoHd"]);
  eq([out.items[0].seriesId, out.items[0].season, out.items[0].episode, out.items[0].live, out.items[0].inSeries], [S1, 2, 3, true, true]);
  eq([out.items[1].seriesId, out.items[1].live, out.items[1].inSeries], [null, true, true]);
  eq(Object.keys(out.series[0]).sort(), ["cover", "description", "id", "poster", "sort", "title"]);
  eq(out.series.length, 1);
  eq(out.series[0].description, "Tekst");
  const exp = 1792152000 + 21600;
  const c = new URL(out.series[0].cover);
  eq(c.searchParams.get("f"), "s/b1.jpg"); eq(c.searchParams.get("e"), String(exp)); eq(c.searchParams.get("s"), await signature(KEY, "s/b1.jpg", exp));
  eq(new URL(out.series[0].poster!).searchParams.get("f"), "s/b1_poster.jpg");
  const text = JSON.stringify(out);
  if (text.includes(KEY) || text.includes("_path") || text.includes("show_")) throw new Error("lekt intern veld of sleutel");
});

Deno.test("v2-lijst: verborgen serie -> inSeries false, video blijft in Live TV; serie ontbreekt", async () => {
  // de verborgen serie staat niet in `series` (de functie vraagt alleen zichtbare series op)
  const out = await listViewV2([row("01", { series_id: S1 }), row("02", { series_id: S1, show_live: false })], [], KEY, NOW);
  eq(out.items.map((i) => [i.id.slice(-2), i.live, i.inSeries, i.seriesId]), [["01", true, false, null]]); // 02: niet live en niet in serie -> weggelaten
  eq(out.series, []);
});

Deno.test("v2-lijst: serie zonder zichtbare aflevering in Series wordt weggelaten", async () => {
  const out = await listViewV2([
    row("01", { series_id: S1, show_series: false }),            // alleen Live TV
    row("02", { series_id: S2 }),
  ], [ser(S1), ser(S2), ser(S3)], KEY, NOW);
  eq(out.series.map((s) => s.id), [S2]);
  eq(out.items.map((i) => [i.id.slice(-2), i.live, i.inSeries, i.seriesId]), [["01", true, false, S1], ["02", true, true, S2]]);
});

Deno.test("v2-lijst: plaatsing Live TV / Series / beide, alleen niet-geplaatste video's vallen weg", async () => {
  const out = await listViewV2([
    row("01", { show_live: true, show_series: false }),
    row("02", { show_live: false, show_series: true }),
    row("03", { show_live: true, show_series: true }),
    row("04", { show_live: false, show_series: false }),
  ], [], KEY, NOW);
  eq(out.items.map((i) => [i.id.slice(-2), i.live, i.inSeries]), [["01", true, false], ["02", false, true], ["03", true, true]]);
});

Deno.test("v2-lijst: sortering sort oplopend, dan created_at aflopend (items en series)", async () => {
  const out = await listViewV2([
    row("01", { sort: 20 }), row("02", { sort: 10, created_at: "2026-11-01T00:00:00Z" }), row("03", { sort: 10, created_at: "2026-12-05T00:00:00Z" }),
    row("04", { sort: 10, created_at: "2026-12-05T00:00:00Z", series_id: S1 }), row("05", { sort: 5, series_id: S2 }),
  ], [ser(S1, { sort: 30 }), ser(S2, { sort: 30, created_at: "2026-12-07T00:00:00Z" })], KEY, NOW);
  eq(out.items.map((i) => i.id.slice(-2)), ["05", "03", "04", "02", "01"]);
  eq(out.series.map((s) => s.id), [S2, S1]);
});

Deno.test("v2-lijst: leeg", async () => {
  eq(await listViewV2([], [], KEY, NOW), { ok: true, ttl: 21600, items: [], series: [] });
});

Deno.test("oude lijst (zonder v): ongewijzigd, platte items zonder serievelden", async () => {
  const out = await listView([row("01", { series_id: S1 })], KEY, NOW);
  eq(Object.keys(out).sort(), ["items", "ok", "ttl"]);
  eq(Object.keys(out.items[0]).sort(), ["cover", "description", "id", "poster", "sort", "title", "video", "videoHd"]);
});

Deno.test("share: serie -> serie; aflevering in zichtbare serie -> serie; losse video of verborgen serie -> video; niets -> null", () => {
  const a = { title: "Serie", description: null, cover_path: "s.jpg" }, b = { title: "Video", description: "x", cover_path: "v.jpg" };
  eq(shareTarget(a, null, null), a);
  eq(shareTarget(null, b, a), a);
  eq(shareTarget(null, b, null), b);
  eq(shareTarget(null, null, null), null);
  eq(shareTarget(null, null, a), null);
});

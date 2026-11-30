// deno test supabase/functions/_shared/trakt_state_test.ts
import { clientEvent, counterPlatform, mergeConnections, traktChange, validTrakt } from "./trakt_state.ts";

function eq(a: unknown, b: unknown, msg = "") {
  const x = JSON.stringify(a), y = JSON.stringify(b);
  if (x !== y) throw new Error(`${msg} verwacht ${y}, kreeg ${x}`);
}
const tok = (r: string, exp: string, extra: Record<string, unknown> = {}) => ({ accessToken: "a-" + r, refreshToken: r, expiresAt: exp, username: "u", ...extra });
const NEW = "2027-02-28T10:00:00Z", OLD = "2027-02-20T10:00:00Z";

Deno.test("oud apparaat met een achterstand overschrijft het nieuwere token niet (ook met een nieuwere updatedAt)", () => {
  const stored = { trakt: tok("r2", NEW), opensubtitles: null, updatedAt: "2026-11-29T20:00:00Z" };
  // apparaat met een klok die voorloopt: nieuwere updatedAt, maar het token is het oude
  const incoming = { trakt: tok("r1", OLD), opensubtitles: { token: "x", username: "k" }, updatedAt: "2026-11-29T23:00:00Z" };
  const m = mergeConnections(stored, incoming);
  eq(m.kept, "trakt_token");
  eq((m.data as any).trakt.refreshToken, "r2");
  eq((m.data as any).opensubtitles.username, "k", "opensubtitles volgt de aanvraag");
  eq((m.data as any).updatedAt, "2026-11-29T23:00:00Z");
});

Deno.test("een vers ververst token wint, ook met een achterlopende klok (updatedAt ouder)", () => {
  const stored = { trakt: tok("r1", OLD), updatedAt: "2026-11-29T20:00:00Z" };
  const incoming = { trakt: tok("r2", NEW), updatedAt: "2026-11-29T19:00:00Z" };
  const m = mergeConnections(stored, incoming);
  eq(m.kept, null);
  eq((m.data as any).trakt.refreshToken, "r2");
});

Deno.test("hetzelfde token opnieuw schrijven is gewoon ok", () => {
  const t = tok("r1", NEW);
  eq(mergeConnections({ trakt: t, updatedAt: "2026-11-01T00:00:00Z" }, { trakt: t, updatedAt: "2026-11-02T00:00:00Z" }).kept, null);
});

Deno.test("trakt: null van een verouderd document koppelt niet los; een bewuste uitlog (niet ouder) wel", () => {
  const stored = { trakt: tok("r1", NEW), updatedAt: "2026-11-29T20:00:00Z" };
  const stale = mergeConnections(stored, { trakt: null, updatedAt: "2026-11-01T00:00:00Z" });
  eq(stale.kept, "trakt_clear");
  eq((stale.data as any).trakt.refreshToken, "r1");
  eq((stale.data as any).updatedAt, "2026-11-29T20:00:00Z", "document niet nieuwer dan de bewaarde stand");
  const logout = mergeConnections(stored, { trakt: null, updatedAt: "2026-11-29T21:00:00Z" });
  eq(logout.kept, null);
  eq((logout.data as any).trakt, null);
  eq(traktChange(stored, logout.data), "cleared");
  // zonder tijden kan het oudere niet worden vastgesteld: uitloggen werkt (liever een uitlog dan een vastzittende koppeling)
  eq(mergeConnections(stored, { trakt: null }).kept, null);
});

Deno.test("een document zonder trakt-sleutel of met een kapot token wist niets", () => {
  const stored = { trakt: tok("r1", NEW), updatedAt: "2026-11-29T20:00:00Z" };
  for (const incoming of [{ opensubtitles: null, updatedAt: "2026-12-01T00:00:00Z" }, { trakt: {}, updatedAt: "2026-12-01T00:00:00Z" },
    { trakt: { refreshToken: "x", expiresAt: "kapot" }, updatedAt: "2026-12-01T00:00:00Z" }, { trakt: { refreshToken: "", expiresAt: NEW } }]) {
    const m = mergeConnections(stored, incoming);
    eq(m.kept, "trakt_missing", JSON.stringify(incoming));
    eq((m.data as any).trakt.refreshToken, "r1");
  }
});

Deno.test("niets om te beschermen: de aanvraag gaat ongewijzigd door", () => {
  const incoming = { trakt: tok("r1", OLD), updatedAt: "2026-11-01T00:00:00Z" };
  eq(mergeConnections(null, incoming), { data: incoming, kept: null });
  eq(mergeConnections({ trakt: null }, incoming).kept, null);
  eq(mergeConnections({ trakt: tok("r2", NEW) }, null).kept, null);
  eq(mergeConnections({ trakt: tok("r2", NEW) }, "tekst").kept, null);
  eq(mergeConnections({ trakt: { refreshToken: "kapot", expiresAt: "?" } }, incoming).kept, null, "kapot opgeslagen token beschermen we niet");
});

Deno.test("traktChange en validTrakt", () => {
  eq(traktChange({ trakt: null }, { trakt: tok("r1", NEW) }), "linked");
  eq(traktChange({ trakt: tok("r1", OLD) }, { trakt: tok("r2", NEW) }), "replaced");
  eq(traktChange({ trakt: tok("r1", OLD) }, { trakt: tok("r1", OLD) }), null);
  eq(validTrakt(null), false);
});

Deno.test("alleen bekende gebeurtenissen en platforms komen in de tellers", () => {
  eq(clientEvent("refresh_invalid_grant"), "refresh_invalid_grant");
  eq(clientEvent("conn_put"), null, "servertellers mag een app niet zelf ophogen");
  eq(clientEvent("willekeurig@mail.nl"), null);
  eq(counterPlatform("TVOS"), "tvos");
  eq(counterPlatform("iPhone 15 van Jan"), "unknown");
});

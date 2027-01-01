// Unittests build 235 (AVG): export (opschonen van geheimen, uitgebreide opbouw) en de bevestigingsmail/-token voor account
// verwijderen of exporteren.
import { assert, assertEquals, assertNotEquals, assertStringIncludes } from "jsr:@std/assert@1";
import { buildExport, REDACTED, redactSecrets, redactUrl } from "./account_export.ts";
import { actionUrl, newActionToken, renderActionMail, tokenHash, validActionToken } from "./account_action_mail.ts";

Deno.test("redactUrl: wachtwoord en geheime query-parameters weg, rest blijft", () => {
  assertEquals(redactUrl("https://srv.example/get.php?username=jan&password=geheim&type=m3u"), "https://srv.example/get.php?username=jan&password=verborgen&type=m3u");
  assertEquals(redactUrl("http://jan:geheim@srv.example:8080/x"), "http://jan:verborgen@srv.example:8080/x");
  assertEquals(redactUrl("https://srv.example/playlist.m3u?token=abc&x=1"), "https://srv.example/playlist.m3u?token=verborgen&x=1");
  assertEquals(redactUrl("https://srv.example/playlist.m3u"), "https://srv.example/playlist.m3u");
  assertEquals(redactUrl("gewone tekst met password=x"), "gewone tekst met password=x");
  assertEquals(redactUrl("https://"), "https://");
});

Deno.test("redactSecrets: secrets, tokens, pincodes; niet-geheime velden blijven", () => {
  const src = {
    id: "a", name: "Mijn server", username: "jan", m3uURL: "http://s.example/get.php?username=jan&password=geheim",
    secrets: { password: "geheim", token: "abc" }, updatedAt: "2027-01-01T00:00:00Z",
  };
  const r = redactSecrets({ sources: [src], trakt: { accessToken: "x", refreshToken: "y", expiresAt: 5, slug: "jan" }, pin: "1234", pinHash: "h", kids: true, nested: { api_key: "k", ok: 1 } }) as Record<string, any>;
  assertEquals(r.sources[0].secrets, { password: REDACTED, token: REDACTED });
  assertEquals(r.sources[0].username, "jan");
  assertStringIncludes(r.sources[0].m3uURL, "password=verborgen");
  assertEquals([r.trakt.accessToken, r.trakt.refreshToken, r.trakt.slug, r.trakt.expiresAt], [REDACTED, REDACTED, "jan", 5]);
  assertEquals([r.pin, r.pinHash, r.kids, r.nested.api_key, r.nested.ok], [REDACTED, REDACTED, true, REDACTED, 1]);
  assert(!JSON.stringify(r).includes("geheim\""), "geen klare wachtwoorden");
  assert(!JSON.stringify(r).includes("abc"));
  // lege pin (null) blijft null: er is niets te verbergen
  assertEquals((redactSecrets({ pin: null, pinHash: "" }) as Record<string, unknown>).pin, null);
});

Deno.test("buildExport: alle onderdelen, geen geheimen, vaste vorm", () => {
  const e = buildExport({
    user: { id: "u1", email: "a@example.invalid", created_at: "2026-01-01T00:00:00Z" },
    profiles: [{ id: "p1", name: "Jan", pinHash: "pbkdf2:x" }], sources: { sources: [{ id: "s", secrets: { password: "pw" } }] },
    sections: { "profile.p1": { myList: [{ id: "x" }] }, connections: { trakt: { accessToken: "T" } } },
    devices: [{ device_id: "d" }], plan: { plan: "free" }, purchases: [{ amount: 1 }], subscriptions: [], payments: [], tickets: [{ number: 1, messages: [] }],
    prefs: { email_opt_out: false }, at: "2027-01-01T00:00:00Z",
  });
  assertEquals(e.format, "bingr-account-export");
  assertEquals(Object.keys(e).sort(), ["account", "devices", "email_preferences", "exported_at", "format", "note", "plan", "profiles", "purchases", "sections", "sources", "support_tickets", "version"]);
  const text = JSON.stringify(e);
  for (const s of ["pbkdf2:x", "\"pw\"", "\"T\""]) assert(!text.includes(s), s);
  assertStringIncludes(text, "\"myList\"");
  assertEquals(e.account.email, "a@example.invalid");
});

Deno.test("actietoken: 256 bit, base64url, hash is sha256 hex, geldigheid van de vorm", async () => {
  const t = newActionToken();
  assert(validActionToken(t));
  assertEquals(t.length, 43);
  assertNotEquals(t, newActionToken());
  const h = await tokenHash(t);
  assertEquals(h.length, 64);
  assert(/^[0-9a-f]{64}$/.test(h));
  assertEquals(await tokenHash("abc"), "ba7816bf8f01cfea414140de5dae2223b00361a396177a9cb410ff61f20015ad"); // SHA-256 testvector
  for (const bad of [null, 5, "", "kort", t + "x", t.slice(0, 42) + "+", "a".repeat(43) + "\n"]) assert(!validActionToken(bad), String(bad));
});

Deno.test("mail: link met token in het fragment, NL en EN, geen afmeldlink, HTML veilig", () => {
  const t = newActionToken();
  for (const kind of ["delete_account", "export_account"] as const) {
    for (const lang of ["nl", "en"] as const) {
      const m = renderActionMail(kind, lang, t, 2027);
      const url = actionUrl(kind, t);
      assertStringIncludes(m.text, url);
      assertStringIncludes(m.html, url.replace(/&/g, "&amp;"));
      assert(url.startsWith("https://bingr.online/account/bevestigen/?a=") && url.includes("#t="));
      assert(!/unsubscribe|afmelden/i.test(m.html + m.text), "geen afmeldlink bij een accountmail");
      assertStringIncludes(m.text, lang === "nl" ? "15 minuten" : "15 minutes");
    }
  }
  assertStringIncludes(renderActionMail("delete_account", "nl", t).subject, "verwijderen");
  assertStringIncludes(renderActionMail("export_account", "en", t).subject, "downloading");
  // een onbekende taal valt terug op Engels
  // deno-lint-ignore no-explicit-any
  assertEquals(renderActionMail("delete_account", "de" as any, t).subject, renderActionMail("delete_account", "en", t).subject);
});

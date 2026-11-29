// Unittests voor de functie app-update: deno test supabase/functions/app-update/app_update_test.ts (zonder netwerk)
import { ANDROID_APK_URL, APPLE_STORE_URL, decide, groupOf, Limiter, normalize, parseBody } from "./logic.ts";

function assertEquals(a: unknown, b: unknown, msg = "") {
  const x = JSON.stringify(a), y = JSON.stringify(b);
  if (x !== y) throw new Error(`${msg} verwacht ${y}, kreeg ${x}`);
}
const on = (g: "apple" | "android", min: number, url: string | null = null) => {
  const s = normalize(null);
  s[g] = { enabled: true, min_build: min, url };
  return s;
};

Deno.test("platformen: apple en android; web, windows en rommel niet", () => {
  for (const p of ["ios", "ipados", "tvos", "macos"]) assertEquals(groupOf(p), "apple");
  for (const p of ["android", "androidtv"]) assertEquals(groupOf(p), "android");
  for (const p of ["web", "windows", "iOS", "", "toString", "__proto__", "constructor", null, 5, {}, undefined]) assertEquals(groupOf(p), null);
});

Deno.test("invoer: alleen platform en een geheel getal", () => {
  assertEquals(parseBody({ platform: "ios", build: 200 }), { group: "apple", build: 200 });
  assertEquals(parseBody({ platform: "androidtv", build: "199" }), { group: "android", build: 199 });
  assertEquals(parseBody({ platform: "ios", build: 0 }), { group: "apple", build: 0 });
  for (const b of [-1, 1.5, "1.5", "abc", "", NaN, Infinity, null, undefined, 1e9, "12345678", [], {}]) {
    assertEquals(parseBody({ platform: "ios", build: b }), null, String(b));
  }
  for (const v of [null, undefined, [], "ios", 5, { build: 3 }, { platform: "web", build: 3 }, { platform: ["ios"], build: 3 }]) assertEquals(parseBody(v), null);
});

Deno.test("standaard uit: nooit verplicht, ook niet bij build 0", () => {
  const s = normalize(null);
  assertEquals(decide(s, "apple", 0).required, false);
  assertEquals(decide(s, "android", 0).required, false);
  assertEquals(normalize("rommel"), s);
  assertEquals(normalize([]), s);
});

Deno.test("verplicht = aan en build kleiner dan het minimum", () => {
  const s = on("android", 205);
  assertEquals(decide(s, "android", 204).required, true);
  assertEquals(decide(s, "android", 205).required, false);
  assertEquals(decide(s, "android", 300).required, false);
  assertEquals(decide(s, "apple", 1).required, false); // andere groep staat uit
});

Deno.test("uit met een minimum: niet verplicht", () => {
  const s = normalize({ apple: { enabled: false, min_build: 500 } });
  assertEquals(decide(s, "apple", 1).required, false);
  assertEquals(decide(s, "apple", 1).min_build, 500);
});

Deno.test("url: ingestelde https-link, anders de standaard van de groep", () => {
  assertEquals(decide(normalize(null), "apple", 1).url, APPLE_STORE_URL);
  assertEquals(decide(normalize(null), "android", 1).url, ANDROID_APK_URL);
  assertEquals(decide(on("apple", 5, "https://example.invalid/x"), "apple", 1).url, "https://example.invalid/x");
  for (const bad of ["http://example.invalid", "javascript:alert(1)", "https://a b", "", 5, "https://" + "a".repeat(600)]) {
    assertEquals(decide(normalize({ apple: { enabled: true, min_build: 5, url: bad } }), "apple", 1).url, APPLE_STORE_URL, String(bad).slice(0, 20));
  }
});

Deno.test("kapotte instellingen vallen terug op uit", () => {
  const s = normalize({ apple: { enabled: "true", min_build: -5 }, android: { enabled: true, min_build: 1.5 } });
  assertEquals(s.apple, { enabled: false, min_build: 0, url: null });
  assertEquals(s.android, { enabled: true, min_build: 0, url: null });
});

Deno.test("limiet per sleutel en per venster", () => {
  const l = new Limiter(2, 1000);
  assertEquals([l.allow("a", 0), l.allow("a", 1), l.allow("a", 2), l.allow("b", 2)], [true, true, false, true]);
  assertEquals(l.allow("a", 1000), true);
});

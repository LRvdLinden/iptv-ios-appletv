// Unittests build 200 (accounts zonder plan): de stap (24/40/48 uur, oude accounts, tussentijds plan = geen stap meer,
// blijvende mailfout, lopende betaling), de taalkeuze en de mails. Gedeelde gevallen: docs/no_plan_cases.json (de database
// test dezelfde in supabase/tests/no_plan_test.sql). Draaien: deno test --allow-read supabase/functions/no-plan/no_plan_test.ts
import { assert, assertEquals, assertMatch, assertNotMatch } from "jsr:@std/assert@1";
import { createdYesterday, langFor, perRun, sameSecret, stageOf, type Status } from "./logic.ts";
import { planUrl, renderNoPlanMail } from "./mail.ts";

const cases = JSON.parse(Deno.readTextFileSync(new URL("../../../docs/no_plan_cases.json", import.meta.url)));
const H = 3_600_000, NOW = Date.parse("2026-12-05T12:00:00Z");

for (const c of cases.stage) {
  Deno.test(`stap: ${c.name}`, () => {
    const [m1, m1h] = c.m1 as [Status, number | null], [m2, m2h] = c.m2 as [Status, number | null];
    const got = stageOf({
      since: NOW - c.since_h * H, m1, m1At: m1h == null ? null : NOW - m1h * H, m2, m2At: m2h == null ? null : NOW - m2h * H,
      hold: !!c.hold, now: NOW,
    });
    assertEquals(got, c.expect);
  });
}
for (const c of cases.lang) Deno.test(`taal: ${JSON.stringify(c.lang)} / ${JSON.stringify(c.country)}`, () => assertEquals(langFor(c.lang, c.country), c.expect));
for (const c of cases.yesterday) Deno.test(`gisteren: ${c.age_h} uur`, () => assertEquals(createdYesterday(NOW - c.age_h * H, NOW), c.expect));

Deno.test("tijdlijn nieuw account: 24/40/48 uur, zonder tussentijds plan", () => {
  // account gemaakt op t0; ronde elk uur; mails worden meteen verstuurd
  const t0 = NOW; let m1: number | null = null, m2: number | null = null, deleted: number | null = null;
  for (let h = 0; h <= 60 && deleted == null; h++) {
    const now = t0 + h * H;
    const s = stageOf({ since: t0, m1: m1 == null ? "none" : "sent", m1At: m1, m2: m2 == null ? "none" : "sent", m2At: m2, hold: false, now });
    if (s === "mail1") m1 = now; else if (s === "mail2") m2 = now; else if (s === "delete") deleted = now;
  }
  assertEquals([m1, m2, deleted].map((x) => (x! - t0) / H), [24, 40, 48]);
});
Deno.test("tijdlijn oud account: mail 1, minstens 16 uur later mail 2, minstens 8 uur later verwijderen", () => {
  const since = NOW - 500 * H; let m1: number | null = null, m2: number | null = null, deleted: number | null = null;
  for (let h = 0; h <= 60 && deleted == null; h++) {
    const now = NOW + h * H;
    const s = stageOf({ since, m1: m1 == null ? "none" : "sent", m1At: m1, m2: m2 == null ? "none" : "sent", m2At: m2, hold: false, now });
    if (s === "mail1") m1 = now; else if (s === "mail2") m2 = now; else if (s === "delete") deleted = now;
  }
  assertEquals([m1, m2, deleted].map((x) => (x! - NOW) / H), [0, 16, 24]);
});
Deno.test("zonder verzonden mail 2 nooit verwijderen (een tussentijds plan stopt het in de database: no_plan_test.sql)", () => {
  for (const since of [30, 100, 5000]) {
    for (const m1 of ["none", "busy", "failed", "sent"] as Status[]) {
      for (const m2 of ["none", "busy", "failed"] as Status[]) {
        const s = stageOf({ since: NOW - since * H, m1, m1At: m1 === "sent" ? NOW - 200 * H : null, m2, m2At: null, hold: false, now: NOW });
        assert(s !== "delete" && s !== "wait_delete", `${since}/${m1}/${m2} -> ${s}`);
      }
    }
  }
});

Deno.test("mail 1 en mail 2: onderwerpen letterlijk, NL en EN", () => {
  const subj = (stage: "mail1" | "mail2", lang: "nl" | "en") => renderNoPlanMail({ stage, lang }).subject;
  assertEquals(subj("mail1", "en"), "Your Bingr account is ready, pick a plan to start");
  assertEquals(subj("mail1", "nl"), "Je Bingr-account staat klaar, kies een plan om te starten");
  assertEquals(subj("mail2", "en"), "Last chance: your Bingr account will be deleted in 8 hours");
  assertEquals(subj("mail2", "nl"), "Laatste kans: je Bingr-account wordt over 8 uur verwijderd");
});
Deno.test("mail 1 teksten en knop", () => {
  const en = renderNoPlanMail({ stage: "mail1", lang: "en" });
  for (const t of ["You created a Bingr account yesterday, but it doesn&#39;t have a plan yet, so Bingr is locked for now.", "Start a subscription and you get a 3-day free trial.", "Cancel any time before it ends and you won&#39;t pay anything.", "Choose a plan", "No plan by tomorrow? Then we&#39;ll delete your account and everything in it, so you don&#39;t have to do anything to remove it.", "Questions? Just reply to this email.", "The Bingr team"]) {
    assert(en.html.includes(t) || en.html.includes(t.replace(/&#39;/g, "'")), t);
  }
  assert(en.text.includes("You created a Bingr account yesterday, but it doesn't have a plan yet, so Bingr is locked for now."));
  const nl = renderNoPlanMail({ stage: "mail1", lang: "nl" });
  for (const t of ["Je hebt gisteren een Bingr-account gemaakt, maar er is nog geen plan gekozen. Daardoor is Bingr voorlopig vergrendeld.", "Start een abonnement en je krijgt 3 dagen gratis proberen. Zeg je het op vóór het afloopt, dan betaal je niets.", "Kies een plan", "Geen plan gekozen? Dan verwijderen we je account en alles wat erin staat. Je hoeft zelf niets te doen om het te laten verwijderen.", "Vragen? Antwoord gewoon op deze mail.", "Het Bingr-team"]) {
    assert(nl.html.includes(t), t);
  }
});
Deno.test("mail 2 teksten en knop", () => {
  const en = renderNoPlanMail({ stage: "mail2", lang: "en" }).text;
  assert(en.includes("Your Bingr account still has no plan. In 8 hours we'll delete it, together with everything in it."));
  assert(en.includes("Pick a plan now and your account stays. You get a 3-day free trial with a subscription."));
  assert(en.includes("Keep my account"));
  const nl = renderNoPlanMail({ stage: "mail2", lang: "nl" }).html;
  for (const t of ["Je Bingr-account heeft nog steeds geen plan. Over 8 uur verwijderen we het, samen met alles wat erin staat.", "Kies nu een plan en je account blijft bestaan. Met een abonnement krijg je 3 dagen gratis proberen.", "Mijn account behouden", "Het Bingr-team"]) assert(nl.includes(t), t);
});
Deno.test("oud account: niet 'gisteren'; aanhef met naam; geen afmeldlink; link naar de plankeuze", () => {
  assertMatch(renderNoPlanMail({ stage: "mail1", lang: "nl", yesterday: false }).text, /Je hebt eerder een Bingr-account gemaakt/);
  assertMatch(renderNoPlanMail({ stage: "mail1", lang: "en", yesterday: false }).text, /You created a Bingr account earlier/);
  assertMatch(renderNoPlanMail({ stage: "mail1", lang: "nl", firstName: "Sanne" }).text, /Hoi Sanne,/);
  assertMatch(renderNoPlanMail({ stage: "mail1", lang: "en" }).text, /^Your Bingr account is ready\n\nYou created/);
  for (const stage of ["mail1", "mail2"] as const) for (const lang of ["nl", "en"] as const) {
    const m = renderNoPlanMail({ stage, lang });
    assertNotMatch(m.html, /unsubscribe|afmelden/i);
    assert(m.html.includes(`href="${planUrl(lang)}"`));
    assertEquals(planUrl(lang), `https://bingr.online/upgrade/?lang=${lang}`);
    assert(!/[一-鿿]/.test(m.html));
  }
});
Deno.test("naam wordt ge-escaped en testmail krijgt [Test]", () => {
  const m = renderNoPlanMail({ stage: "mail1", lang: "en", firstName: "<b>x</b>", test: true });
  assert(!m.html.includes("<b>x</b>"));
  assert(m.subject.startsWith("[Test] "));
});
Deno.test("perRun en geheim", () => {
  assertEquals(perRun(undefined), 50); assertEquals(perRun(20), 20); assertEquals(perRun(0), 50); assertEquals(perRun(500), 50);
  assert(sameSecret("a".repeat(32), "a".repeat(32))); assert(!sameSecret("a".repeat(32), "b".repeat(32))); assert(!sameSecret("", ""));
});

// deno test --allow-read --allow-env supabase/functions/_shared/paywall_201_test.ts
// Build 201: de paywall-gaten van de audit. Elke test noemt het gat (1 t/m 7). Alleen nep-gegevens (example.invalid, vaste id's).
import { assert, assertEquals } from "jsr:@std/assert@1";
import { activationRequiredFor } from "./access.ts";
import { appleLegacyRefusal, appleSubGuard, guestLegacyAllowed, normalizePremium, type StripeSub } from "./premium.ts";
import { limitPlainKids } from "./profiles.ts";
import { fingerprintOf, trialGuard } from "./premium_trial.ts";
import { premiumInfo, revokePremiumPayment, revokeSubByPayment, saveAppleSub, saveStripeSub } from "./premium_store.ts";
import { normalizeLifetime } from "./lifetime.ts";
import { fakeDb } from "./testdb.ts";

const U1 = "00000000-0000-4000-8000-0000000000a1";
const NOW = "2026-12-10T12:00:00.000Z";
const iso = (d: string) => new Date(d).toISOString();
const S = normalizePremium({ enabled: true, new_from_web: "2026-11-21T12:00:00+01:00", new_from_apple: "2026-12-05T00:00:00+01:00", existing_from: "2026-12-01T00:01:00+01:00", grace_days: 3 });
const mk = (rpcs: Record<string, (a: Record<string, unknown>) => unknown> = {}) =>
  fakeDb({ premium_subscriptions: ["apple_original_transaction_id", "stripe_subscription_id"], premium_trials: ["user_id"] }, { bingr_premium_mirror: () => "keep", bingr_premium_trial_seen: () => false, ...rpcs });

// ---------- gat 1: gast-checkout van de oude Lifetime ----------
Deno.test("gat 1: gast zonder plan mag de oude Lifetime alleen kopen zolang Premium voor web/Android niet meedoet", () => {
  const T = Date.parse("2026-12-10T00:00:00Z");
  assertEquals(guestLegacyAllowed(normalizePremium(null), T), true); // uit
  assertEquals(guestLegacyAllowed(normalizePremium({ enabled: true, new_from_web: null }), T), true); // aan, maar groep web nog niet gezet
  assertEquals(guestLegacyAllowed(normalizePremium({ enabled: true, new_from_web: "2026-12-20T00:00:00+01:00" }), T), true); // datum nog niet bereikt
  assertEquals(guestLegacyAllowed(normalizePremium({ enabled: true, new_from_web: "2026-11-21T12:00:00+01:00" }), T), false); // groep web doet mee
  assertEquals(guestLegacyAllowed(normalizePremium({ enabled: false, new_from_web: "2026-11-21T12:00:00+01:00" }), T), true); // hoofdschakelaar uit
});

// ---------- gat 2: Apple-abonnement na terugbetaling ----------
const APP = (o: Record<string, unknown> = {}) => ({
  originalTransactionId: "1000000000000001", productId: "bingr.premium.yearly", plan: "year" as const, status: "active" as const,
  expires_at: iso("2027-12-01T00:00:00Z"), trial: false, will_renew: true, environment: "live" as const,
  transactionId: "2000000000000002", signedAt: iso("2026-12-01T10:00:00Z"), purchasedAt: iso("2026-12-01T09:59:00Z"), ...o,
});
Deno.test("gat 2: appleSubGuard, revoked blijft revoked tenzij een echt nieuwe aankoop", () => {
  const revoked = { status: "revoked", expires_at: iso("2027-12-01T00:00:00Z"), apple_signed_at: iso("2026-12-02T10:00:00Z"), apple_last_transaction_id: "2000000000000002", revoked_at: iso("2026-12-02T10:00:00Z") };
  // dezelfde (eerder onderschepte) JWS, van vóór de terugbetaling
  assertEquals(appleSubGuard(revoked, { status: "active", expires_at: iso("2027-12-01T00:00:00Z"), signedAt: iso("2026-12-01T10:00:00Z"), transactionId: "2000000000000002", purchasedAt: iso("2026-12-01T09:59:00Z") }), { accept: false, reason: "revoked" });
  // een andere, oudere transactie (eerdere verlenging) van vóór de intrekking
  assertEquals(appleSubGuard(revoked, { status: "active", expires_at: iso("2027-01-01T00:00:00Z"), signedAt: iso("2026-12-03T10:00:00Z"), transactionId: "1999", purchasedAt: iso("2026-11-01T00:00:00Z") }), { accept: false, reason: "revoked" });
  // de ingetrokken transactie zelf later opnieuw gesigneerd (nieuwe signedDate, zelfde transactie): nog steeds niet
  assertEquals(appleSubGuard(revoked, { status: "active", expires_at: iso("2027-12-01T00:00:00Z"), signedAt: iso("2026-12-09T10:00:00Z"), transactionId: "2000000000000002", purchasedAt: iso("2026-12-01T09:59:00Z") }), { accept: false, reason: "revoked" });
  // zonder bekend aankoopmoment: nooit
  assertEquals(appleSubGuard(revoked, { status: "active", expires_at: iso("2028-12-01T00:00:00Z"), transactionId: "3" }), { accept: false, reason: "revoked" });
  // een echt nieuwe aankoop (andere transactie, na de intrekking)
  assertEquals(appleSubGuard(revoked, { status: "active", expires_at: iso("2028-01-01T00:00:00Z"), signedAt: iso("2026-12-05T00:00:00Z"), transactionId: "3000000000000003", purchasedAt: iso("2026-12-05T00:00:00Z") }), { accept: true });
  // een melding dat het weer is ingetrokken is altijd goed (idempotent)
  assertEquals(appleSubGuard(revoked, { status: "revoked", expires_at: null }), { accept: true });
  // een verlopen-melding na de terugbetaling zet hem niet om naar expired
  assertEquals(appleSubGuard(revoked, { status: "expired", expires_at: iso("2027-12-01T00:00:00Z"), signedAt: iso("2026-12-09T00:00:00Z") }), { accept: false, reason: "revoked" });
});
Deno.test("gat 2: appleSubGuard, volgorde en verlopen abonnementen", () => {
  const active = { status: "active", expires_at: iso("2027-01-10T00:00:00Z"), apple_signed_at: iso("2026-12-10T10:00:00Z") };
  assertEquals(appleSubGuard(null, { status: "active", expires_at: iso("2027-01-10T00:00:00Z") }), { accept: true }); // nieuwe rij
  assertEquals(appleSubGuard(active, { status: "expired", expires_at: iso("2026-12-10T00:00:00Z"), signedAt: iso("2026-12-10T09:00:00Z") }), { accept: false, reason: "stale" }); // oudere notificatie
  assertEquals(appleSubGuard(active, { status: "expired", expires_at: iso("2026-12-10T00:00:00Z"), signedAt: iso("2026-12-11T09:00:00Z") }), { accept: false, reason: "older_period" }); // EXPIRED van de vorige periode
  assertEquals(appleSubGuard(active, { status: "active", expires_at: iso("2027-02-10T00:00:00Z"), signedAt: iso("2026-12-11T09:00:00Z") }), { accept: true }); // verlenging
  assertEquals(appleSubGuard(active, { status: "canceled", expires_at: iso("2027-01-10T00:00:00Z"), signedAt: iso("2026-12-11T09:00:00Z") }), { accept: true }); // uitzetten automatisch verlengen
  const expired = { status: "expired", expires_at: iso("2027-01-10T00:00:00Z"), apple_signed_at: iso("2027-01-10T00:00:00Z") };
  assertEquals(appleSubGuard(expired, { status: "active", expires_at: iso("2027-01-10T00:00:00Z"), signedAt: iso("2027-01-10T01:00:00Z") }), { accept: false, reason: "not_newer" }); // afgespeeld
  assertEquals(appleSubGuard(expired, { status: "trialing", expires_at: iso("2026-12-20T00:00:00Z"), signedAt: iso("2027-02-01T00:00:00Z") }), { accept: false, reason: "older_period" });
  assertEquals(appleSubGuard(expired, { status: "active", expires_at: iso("2027-02-10T00:00:00Z"), signedAt: iso("2027-02-01T00:00:00Z") }), { accept: true }); // echt verlengd
  assertEquals(appleSubGuard(expired, { status: "expired", expires_at: iso("2027-01-10T00:00:00Z"), signedAt: iso("2027-02-01T00:00:00Z") }), { accept: true }); // zelfde melding nogmaals
});
Deno.test("gat 2: saveAppleSub zet een ingetrokken abonnement niet terug (apple_verify), ook niet na een tweede keer", async () => {
  const db = mk();
  assert((await saveAppleSub(db, S, APP(), U1, iso("2026-12-01T10:00:00Z"))).ok);
  assertEquals(db.tab("premium_subscriptions")[0].status, "active");
  // terugbetaald (notificatie REFUND met revocationDate)
  const r = await saveAppleSub(db, S, APP({ status: "revoked", signedAt: iso("2026-12-02T10:00:00Z"), revokedAt: iso("2026-12-02T09:00:00Z") }), null, iso("2026-12-02T10:00:01Z"));
  assert(r.ok && !r.ignored);
  const row = () => db.tab("premium_subscriptions")[0];
  assertEquals([row().status, row().access_until, row().will_renew], ["revoked", null, false]);
  assertEquals(row().revoked_at, iso("2026-12-02T09:00:00Z"));
  // dezelfde onderschepte JWS via apple_verify
  const again = await saveAppleSub(db, S, APP(), U1, iso("2026-12-03T10:00:00Z"));
  assert(again.ok && again.ignored === "revoked");
  assertEquals([row().status, row().access_until], ["revoked", null]);
  // een echt nieuwe aankoop (andere transactie, na de terugbetaling) mag wel
  const fresh = await saveAppleSub(db, S, APP({ transactionId: "2000000000000009", signedAt: iso("2026-12-05T10:00:00Z"), purchasedAt: iso("2026-12-05T10:00:00Z"), expires_at: iso("2027-12-05T00:00:00Z") }), U1, iso("2026-12-05T10:00:01Z"));
  assert(fresh.ok && !fresh.ignored);
  assertEquals([row().status, row().revoked_at], ["active", null]);
});
Deno.test("gat 2: apple-notify in verkeerde volgorde (oudere notificatie na REFUND of na verlenging) verandert niets", async () => {
  const db = mk();
  await saveAppleSub(db, S, APP({ signedAt: iso("2026-12-01T10:00:00Z") }), U1, NOW);
  // DID_RENEW (signed 12-10) komt eerder binnen dan een oudere DID_FAIL_TO_RENEW (signed 12-05)
  await saveAppleSub(db, S, APP({ expires_at: iso("2028-12-01T00:00:00Z"), signedAt: iso("2026-12-10T10:00:00Z"), transactionId: "2000000000000010" }), null, NOW);
  const late = await saveAppleSub(db, S, APP({ status: "grace", expires_at: iso("2027-12-01T00:00:00Z"), signedAt: iso("2026-12-05T10:00:00Z") }), null, NOW);
  assert(late.ok && late.ignored === "stale");
  assertEquals(db.tab("premium_subscriptions")[0].status, "active");
  assertEquals(db.tab("premium_subscriptions")[0].expires_at, iso("2028-12-01T00:00:00Z"));
});
Deno.test("gat 2: een rij van een ander account blijft owned_by_other_account; een genegeerde melding koppelt wel een rij zonder account", async () => {
  const db = mk();
  await saveAppleSub(db, S, APP(), null, NOW); // notificatie eerst: rij zonder account
  const a = await saveAppleSub(db, S, APP({ signedAt: iso("2026-11-30T10:00:00Z") }), U1, NOW); // oudere JWS van de app
  assert(a.ok && a.ignored === "stale" && a.userId === U1);
  assertEquals(db.tab("premium_subscriptions")[0].user_id, U1);
  const b = await saveAppleSub(db, S, APP(), "00000000-0000-4000-8000-0000000000b2", NOW);
  assertEquals(b.ok, false);
});

// ---------- gat 3: oud Apple-Lifetime-product ----------
Deno.test("gat 3: het oude Apple-Lifetime-product wordt server-side geweigerd na de overgang, bestaande aankopen blijven geldig", () => {
  const before = iso("2026-12-04T23:00:00+01:00"), after = iso("2026-12-05T00:00:01+01:00");
  assertEquals(appleLegacyRefusal(S, { purchasedAt: before, createdAt: "2026-01-01T00:00:00Z" }), false); // aankoop van vóór new_from_apple, oud account
  assertEquals(appleLegacyRefusal(S, { purchasedAt: after, createdAt: "2026-01-01T00:00:00Z" }), true); // Apple-groep doet mee
  // vóór new_from_apple, maar een web-/Android-account van ná new_from_web: de aankoop zelf (op dat moment) is geweigerd
  assertEquals(appleLegacyRefusal(S, { purchasedAt: before, createdAt: "2026-11-25T00:00:00Z" }), true);
  // een aankoop van vóór new_from_web, restore op een nieuw account: geldig (de aankoop is ouder dan de overgang)
  assertEquals(appleLegacyRefusal(S, { purchasedAt: iso("2026-11-01T00:00:00Z"), createdAt: "2026-11-25T00:00:00Z" }), false);
  // zonder aankoopmoment telt nu
  assertEquals(appleLegacyRefusal(S, { createdAt: "2026-01-01T00:00:00Z" }, Date.parse(after)), true);
  assertEquals(appleLegacyRefusal(S, { createdAt: "2026-01-01T00:00:00Z" }, Date.parse(before)), false);
  // Premium uit: alles zoals nu
  assertEquals(appleLegacyRefusal(normalizePremium(null), { purchasedAt: after, createdAt: "2026-12-04T00:00:00Z" }), false);
});

// ---------- gat 4: proef herhalen ----------
const SUB = (o: Partial<StripeSub> = {}): StripeSub => ({
  stripe_subscription_id: "sub_1AbC", stripe_customer_id: "cus_1", stripe_price_id: "price_1", plan: "year", status: "trialing", will_renew: true,
  expires_at: iso("2026-12-13T12:00:00Z"), trial_until: iso("2026-12-13T12:00:00Z"), started_at: NOW, canceled_at: null, mode: "test", userId: U1, claimToken: null, ...o,
});
Deno.test("gat 4: kaartvingerafdruk uit het abonnement", () => {
  assertEquals(fingerprintOf({ default_payment_method: { card: { fingerprint: "AbCdEf123456" } } }), "AbCdEf123456");
  assertEquals(fingerprintOf({ default_payment_method: "pm_123" }), null);
  assertEquals(fingerprintOf(null), null);
  assertEquals(fingerprintOf({ default_payment_method: { card: { fingerprint: "x y" } } }), null);
});
Deno.test("gat 4: herhaalde proef = geen proef, geen toegang en het abonnement wordt opgezegd; eerste proef gaat gewoon door", async () => {
  const calls: string[] = [];
  const seen = new Set<string>();
  const db = mk({ bingr_premium_trial_check: (a) => { const k = String(a.p_stripe_sub); calls.push(`${k}|${a.p_user ?? ""}|${a.p_email ?? ""}`); return seen.has("bekend") ? "repeat" : "new"; } });
  const cancelled: string[] = [];
  const cancel = (id: string) => { cancelled.push(id); return Promise.resolve({ ok: true, status: 200 }); };
  const first = await saveStripeSub(db, S, SUB(), undefined, NOW, trialGuard(db, null, {}, cancel));
  assert(first.ok && !first.trialRepeat);
  assertEquals(db.tab("premium_subscriptions")[0].status, "trialing");
  assertEquals(db.tab("premium_trials").length, 1);
  assertEquals(cancelled, []);
  // tweede proef (zelfde e-mailadres of kaart: het register zegt repeat)
  seen.add("bekend");
  const db2 = mk({ bingr_premium_trial_check: () => "repeat" });
  const rep = await saveStripeSub(db2, S, SUB({ stripe_subscription_id: "sub_2XyZ" }), undefined, NOW, trialGuard(db2, null, {}, cancel));
  assert(rep.ok && rep.trialRepeat === true);
  const row = db2.tab("premium_subscriptions")[0];
  assertEquals([row.status, row.trial_until, row.access_until, row.will_renew], ["expired", null, null, false]);
  assertEquals(db2.tab("premium_trials").length, 0); // geen proef vastgelegd
  assertEquals(cancelled, ["sub_2XyZ"]);
});
Deno.test("gat 4: een gast (zonder account) geeft het e-mailadres mee; een storing in het register blokkeert nooit een betaling; 404 bij opzeggen is goed", async () => {
  const seenArgs: Record<string, unknown>[] = [];
  const db = mk({ bingr_premium_trial_check: (a) => { seenArgs.push(a); return "repeat"; } });
  const r = await saveStripeSub(db, S, SUB({ userId: null }), undefined, NOW, trialGuard(db, null, { email: "gast@example.invalid" }, () => Promise.resolve({ ok: false, status: 404 })));
  assert(r.ok && r.trialRepeat);
  assertEquals([seenArgs[0].p_user, seenArgs[0].p_email, seenArgs[0].p_stripe_sub], [null, "gast@example.invalid", "sub_1AbC"]);
  // storing (de rpc bestaat niet): ok, de proef gaat door
  const db2 = fakeDb({ premium_subscriptions: ["stripe_subscription_id"] }, { bingr_premium_mirror: () => "keep" });
  const e = await saveStripeSub(db2, S, SUB(), undefined, NOW, trialGuard(db2, null));
  assert(e.ok && !e.trialRepeat);
  assertEquals(db2.tab("premium_subscriptions")[0].status, "trialing");
  // opzeggen mislukt (geen 404): fout, zodat Stripe het event opnieuw stuurt
  let threw = false;
  try { await saveStripeSub(db, S, SUB({ stripe_subscription_id: "sub_9" }), undefined, NOW, trialGuard(db, null, {}, () => Promise.resolve({ ok: false, status: 500 }))); } catch { threw = true; }
  assert(threw);
  // zonder proef (actief) wordt het register niet geraadpleegd
  let asked = 0;
  const db3 = mk({ bingr_premium_trial_check: () => { asked++; return "repeat"; } });
  await saveStripeSub(db3, S, SUB({ status: "active", trial_until: null, stripe_subscription_id: "sub_3" }), undefined, NOW, trialGuard(db3, null));
  assertEquals(asked, 0);
});
Deno.test("gat 4: trial_used telt ook een eerder gezien e-mailadres (register), ook van een verwijderd account", async () => {
  const none = await premiumInfo(mk(), U1);
  assertEquals(none.trialUsed, false);
  const seen = await premiumInfo(mk({ bingr_premium_trial_seen: () => true }), U1);
  assertEquals(seen.trialUsed, true);
  assertEquals(seen.hadSubscription, false);
});

// ---------- gat 5: terugbetaling / dispute van een abonnementsbetaling ----------
function withPayment() {
  const db = mk();
  db.tab("premium_subscriptions").push({ id: 7, user_id: U1, provider: "stripe", plan: "year", status: "active", will_renew: true, stripe_subscription_id: "sub_1AbC", access_until: iso("2027-12-01T00:00:00Z") });
  db.tab("premium_payments").push({ id: "in_1", subscription_id: 7, user_id: U1, payment_intent: "pi_1", amount: 2999, refunded_amount: 0 });
  return db;
}
Deno.test("gat 5: volledige refund of dispute trekt het abonnement in en zegt het op bij Stripe; idempotent", async () => {
  const db = withPayment();
  const cancelled: string[] = [];
  const cancel = (id: string) => { cancelled.push(id); return Promise.resolve({ ok: true, status: 200 }); };
  assertEquals(await revokePremiumPayment(db, "pi_1", "premium_refund_revoked", cancel, NOW), "premium_refund_revoked");
  const sub = db.tab("premium_subscriptions")[0];
  assertEquals([sub.status, sub.access_until, sub.will_renew, sub.canceled_at], ["revoked", null, false, NOW]);
  assertEquals(cancelled, ["sub_1AbC"]);
  // nogmaals (Stripe stuurt opnieuw): blijft revoked, opzeggen is veilig herhaalbaar
  assertEquals(await revokePremiumPayment(db, "pi_1", "premium_disputed_revoked", () => Promise.resolve({ ok: false, status: 404 }), NOW), "premium_disputed_revoked");
  assertEquals(db.tab("premium_subscriptions")[0].status, "revoked");
  // een laat subscription.updated-event (active) zet hem niet terug
  const late = await saveStripeSub(db, S, SUB({ status: "active", trial_until: null, expires_at: iso("2027-12-01T00:00:00Z") }), undefined, NOW);
  assert(late.ok);
  assertEquals([db.tab("premium_subscriptions")[0].status, db.tab("premium_subscriptions")[0].access_until], ["revoked", null]);
});
Deno.test("gat 5: onbekende betaling, geen sleutel, en opzeggen mislukt", async () => {
  const db = withPayment();
  assertEquals(await revokePremiumPayment(db, "pi_onbekend", "x", () => Promise.resolve({ ok: true, status: 200 })), "x_no_sub");
  assertEquals((await revokeSubByPayment(db, "pi_onbekend")).found, false);
  assertEquals(await revokePremiumPayment(db, "pi_1", "x", null, NOW), "x_no_key"); // lokaal wel ingetrokken
  assertEquals(db.tab("premium_subscriptions")[0].status, "revoked");
  const db2 = withPayment();
  let threw = false;
  try { await revokePremiumPayment(db2, "pi_1", "x", () => Promise.resolve({ ok: false, status: 500 }), NOW); } catch { threw = true; }
  assert(threw);
  assertEquals(db2.tab("premium_subscriptions")[0].status, "revoked"); // lokaal al ingetrokken; de retry doet alleen het opzeggen
});

// ---------- gat 6: kinderprofielen ----------
Deno.test("gat 6: een gratis account kan niet via de leesbare kopie een kinderprofiel toevoegen; bestaande en Lifetime blijven", () => {
  const sealed = [{ id: "P1", isMain: true }, { id: "K1", kids: true, updatedAt: "2026-10-01T00:00:00Z" }];
  const plain = [{ id: "P1", isMain: true }, { id: "k1", kids: true }, { id: "K2", kids: true, name: "Nieuw" }, { id: "K3", kids: true, deleted: true }];
  const out = limitPlainKids(plain, sealed, true, false);
  assertEquals(out.map((p) => p.kids === true), [false, true, false, true]); // bestaand K1 (hoofdletterongevoelig) en tombstone blijven; K2 verliest kids
  assertEquals(out[2].name, "Nieuw");
  assertEquals(limitPlainKids(plain, sealed, true, true), plain); // Lifetime
  assertEquals(limitPlainKids(plain, [], false, false), plain); // nog niet versleuteld overgezet: niets aanraken
});

// ---------- gat 7: proxy's ----------
const LT = normalizeLifetime(null);
const settings = (premium: unknown) => ({ lifetime: LT, iap: { apple: false, product_id: "x" }, euApple: false, upgradeLink: null, premium: normalizePremium(premium) } as never);
const planDb = (plan: Record<string, unknown> | null, sub: Record<string, unknown> | null = null) => {
  const db = fakeDb({}, { bingr_premium_trial_seen: () => false });
  if (plan) db.tab("account_plans").push({ user_id: U1, ...plan });
  if (sub) db.tab("premium_subscriptions").push({ user_id: U1, provider: "stripe", plan: "year", status: "active", will_renew: true, ...sub });
  return db;
};
Deno.test("gat 7: activationRequiredFor: zonder plan geweigerd zodra Premium meedoet; met plan, bij uit en bij een storing niet", async () => {
  const on = { enabled: true, new_from_web: "2026-11-21T12:00:00+01:00", existing_from: "2026-12-01T00:01:00+01:00" };
  const T = Date.parse("2026-12-10T00:00:00Z");
  const user = { id: U1, created_at: "2026-11-30T00:00:00Z" };
  assertEquals(await activationRequiredFor(planDb(null), settings(on), user, "web", T), true); // nieuw account zonder plan
  assertEquals(await activationRequiredFor(planDb(null), settings(on), { id: U1, created_at: "2026-01-01T00:00:00Z" }, "web", T), true); // bestaand, na existing_from
  assertEquals(await activationRequiredFor(planDb({ plan: "lifetime", source: "legacy" }), settings(on), user, "web", T), false); // Lifetime
  assertEquals(await activationRequiredFor(planDb({ plan: "lifetime", source: "subscription", premium_until: "2027-01-01T00:00:00Z" }, { expires_at: "2027-01-01T00:00:00Z", access_until: "2027-01-01T00:00:00Z" }), settings(on), user, "web", T), false);
  assertEquals(await activationRequiredFor(planDb({ plan: "lifetime", source: "subscription", premium_until: "2026-12-01T00:00:00Z" }), settings(on), user, "web", T), true); // verlopen spiegel
  assertEquals(await activationRequiredFor(planDb(null), settings({ ...on, enabled: false }), user, "web", T), false); // alles uit = zoals nu
  assertEquals(await activationRequiredFor(planDb(null), settings(on), user, "ios", T), false); // Apple-groep doet nog niet mee
  const broken = { from: () => ({ select: () => ({ eq: () => ({ maybeSingle: () => Promise.resolve({ data: null, error: { message: "stuk" } }) }) }) }) };
  assertEquals(await activationRequiredFor(broken, settings(on), user, "web", T), false); // storing: toelaten
});

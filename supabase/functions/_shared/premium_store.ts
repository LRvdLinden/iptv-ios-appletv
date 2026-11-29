// Build 181 (Bingr Premium): database-stappen voor abonnementen (tabellen premium_subscriptions, premium_trials,
// premium_payments en de spiegel in account_plans; supabase/schema.sql, blok "unittest premium"). Gedeeld door
// device-auth, billing, stripe-webhook en apple-notify. Alles idempotent; fouten bevatten alleen een code.
import { sha256Hex, emailHash, CLAIM_DAYS } from "./billing.ts";
import type { TrialGuard } from "./premium_trial.ts";
import {
  accessUntil, appleSubGuard, type PremiumPayment, type PremiumSettings, type StripeSub, type SubPlan, type SubRow, type SubStatus,
} from "./premium.ts";

// deno-lint-ignore no-explicit-any
type Db = any;
const fail = (where: string, e: { code?: string } | null) => new Error(`${where}: ${e?.code ?? "fout"}`);
export const SUB_COLUMNS = "id,user_id,provider,plan,status,will_renew,expires_at,trial_until,access_until,stripe_customer_id,stripe_subscription_id,mode";

export type PremiumInfo = { subscription: SubRow | null; trialUsed: boolean; hadSubscription: boolean; customer: string | null };
/** De beste rij van dit account (actief eerst, hoogste access_until; anders de laatst bijgewerkte), en of er een proef was. */
export async function premiumInfo(db: Db, userId: string): Promise<PremiumInfo> {
  const uid = userId.toLowerCase();
  const [subs, trial, seen] = await Promise.all([
    db.from("premium_subscriptions").select(SUB_COLUMNS).eq("user_id", uid).order("access_until", { ascending: false, nullsFirst: false })
      .order("updated_at", { ascending: false }).limit(5),
    db.from("premium_trials").select("user_id").eq("user_id", uid).maybeSingle(),
    // build 201: ook een eerdere proef met hetzelfde (genormaliseerde) e-mailadres telt, ook van een verwijderd account
    Promise.resolve(db.rpc("bingr_premium_trial_seen", { p_user: uid })).then((r: { data: unknown; error: { code?: string } | null }) => {
      if (r.error) { console.error("bingr_premium_trial_seen", r.error.code ?? "fout"); return false; }
      return r.data === true;
    }),
  ]);
  if (subs.error) throw fail("premium_subscriptions", subs.error);
  if (trial.error) throw fail("premium_trials", trial.error);
  const rows = (subs.data ?? []) as (SubRow & { stripe_customer_id: string | null; provider: string })[];
  const r = rows[0] ?? null;
  return {
    subscription: r ? { provider: r.provider as SubRow["provider"], plan: r.plan, status: r.status, expires_at: r.expires_at, trial_until: r.trial_until,
      will_renew: !!r.will_renew, access_until: r.access_until } : null,
    trialUsed: !!trial.data || seen, hadSubscription: rows.length > 0,
    customer: rows.find((x) => x.stripe_customer_id)?.stripe_customer_id ?? null,
  };
}

/** Spiegel in account_plans bijwerken (Lifetime-bescherming in de database: bingr_premium_mirror). */
export async function mirror(db: Db, userId: string | null): Promise<string> {
  if (!userId) return "no_user";
  const { data, error } = await db.rpc("bingr_premium_mirror", { p_user: userId.toLowerCase() });
  if (error) throw fail("bingr_premium_mirror", error);
  return String(data ?? "keep");
}
async function markTrial(db: Db, userId: string, provider: string, subId: number | null) {
  const { error } = await db.from("premium_trials").upsert({ user_id: userId, provider, subscription_id: subId }, { onConflict: "user_id", ignoreDuplicates: true });
  if (error && error.code !== "23503") throw fail("premium_trials", error);
}

export type SaveResult = { ok: true; id: number; userId: string | null; mirror: string; ignored?: "revoked" | "stale" | "older_period" | "not_newer"; trialRepeat?: true } | { ok: false; error: "owned_by_other_account" };
/**
 * Stripe-abonnement vastleggen (op stripe_subscription_id). Een abonnement verhuist nooit naar een ander account: een
 * bestaande user_id blijft; zonder user_id (gast) koppelt alleen claimen of `forUser` (account uit de Checkout Session).
 */
export async function saveStripeSub(db: Db, s: PremiumSettings, sub: StripeSub, forUser?: string | null, nowIso = new Date().toISOString(),
  guard?: TrialGuard): Promise<SaveResult> {
  const { data: prev, error: pe } = await db.from("premium_subscriptions").select("id,user_id,claim_token_hash,status").eq("stripe_subscription_id", sub.stripe_subscription_id).maybeSingle();
  if (pe) throw fail("premium_subscriptions", pe);
  // build 201: een ingetrokken abonnement (volledige terugbetaling of chargeback) wordt nooit meer actief door een laat of
  // opnieuw afgespeeld Stripe-event; Stripe-abonnementen komen na opzeggen niet terug (een nieuw abonnement = een nieuwe sub_-id)
  if (prev?.status === "revoked") return { ok: true, id: prev.id, userId: prev.user_id ? String(prev.user_id).toLowerCase() : null, mirror: await mirror(db, prev.user_id ?? null) };
  const want = (forUser ?? sub.userId)?.toLowerCase() ?? null;
  let repeated = false;
  // build 201: een herhaalde proef (adres of kaart al eerder gezien) krijgt geen proef en geen toegang; het abonnement is dan
  // bij Stripe opgezegd (de guard doet dat) en komt hier als verlopen binnen
  if (guard && sub.status === "trialing" && sub.trial_until && (await guard({ stripe_subscription_id: sub.stripe_subscription_id, userId: prev?.user_id ?? want })) === "repeat") {
    sub = { ...sub, status: "expired", trial_until: null, expires_at: nowIso, will_renew: false };
    repeated = true;
  }
  if (prev?.user_id && want && String(prev.user_id).toLowerCase() !== want) return { ok: false, error: "owned_by_other_account" };
  const userId = prev?.user_id ? String(prev.user_id).toLowerCase() : want;
  const row: Record<string, unknown> = {
    provider: "stripe", plan: sub.plan, status: sub.status, will_renew: sub.will_renew, expires_at: sub.expires_at, trial_until: sub.trial_until,
    access_until: accessUntil(sub, s.grace_days), started_at: sub.started_at, canceled_at: sub.canceled_at, mode: sub.mode,
    stripe_subscription_id: sub.stripe_subscription_id, stripe_customer_id: sub.stripe_customer_id, stripe_price_id: sub.stripe_price_id,
    user_id: userId, updated_at: nowIso,
  };
  if (!userId && sub.claimToken && !prev?.claim_token_hash) {
    row.claim_token_hash = await sha256Hex(sub.claimToken);
    row.claim_expires_at = new Date(Date.now() + CLAIM_DAYS * 86_400_000).toISOString();
  }
  const { data, error } = await db.from("premium_subscriptions").upsert(row, { onConflict: "stripe_subscription_id" }).select("id").single();
  if (error?.code === "23503") { // account verwijderd
    const { data: d2, error: e2 } = await db.from("premium_subscriptions").upsert({ ...row, user_id: null, user_deleted_at: nowIso }, { onConflict: "stripe_subscription_id" }).select("id").single();
    if (e2) throw fail("premium_subscriptions", e2);
    return { ok: true, id: d2.id, userId: null, mirror: "account_deleted", ...(repeated ? { trialRepeat: true as const } : {}) };
  }
  if (error) throw fail("premium_subscriptions", error);
  if (userId && sub.trial_until) await markTrial(db, userId, "stripe", data.id);
  return { ok: true, id: data.id, userId, mirror: await mirror(db, userId), ...(repeated ? { trialRepeat: true as const } : {}) };
}
/** E-mailhash van een gast-abonnement (voor automatisch koppelen via het bevestigde adres). */
export async function setClaimEmail(db: Db, stripeSubId: string, email: string) {
  const { error } = await db.from("premium_subscriptions").update({ claim_email_hash: await emailHash(email) })
    .eq("stripe_subscription_id", stripeSubId).is("user_id", null).is("claim_email_hash", null);
  if (error) throw fail("premium_subscriptions", error);
}
export async function claimMailedSub(db: Db, stripeSubId: string) {
  const { data, error } = await db.from("premium_subscriptions").update({ claim_notified_at: new Date().toISOString() })
    .eq("stripe_subscription_id", stripeSubId).is("claim_notified_at", null).select("id");
  if (error) throw fail("premium_subscriptions", error);
  return (data ?? []).length > 0;
}

export type AppleSubInput = { originalTransactionId: string; productId: string; plan: SubPlan; status: SubStatus; expires_at: string | null; trial: boolean;
  will_renew: boolean; grace_until?: string | null; environment: "live" | "test";
  /** build 201 (alle optioneel): voor de controle op afgespeelde of omgekeerde berichten (appleSubGuard) */
  transactionId?: string | null; signedAt?: string | null; purchasedAt?: string | null; revokedAt?: string | null };
/**
 * Apple-abonnement vastleggen (op apple_original_transaction_id). `userId` (apple_verify) koppelt een rij zonder account;
 * een rij van een ander account geeft owned_by_other_account. Zonder `userId` (apple-notify) alleen bijwerken of een rij
 * zonder account aanmaken.
 */
export async function saveAppleSub(db: Db, s: PremiumSettings, a: AppleSubInput, userId: string | null, nowIso = new Date().toISOString()): Promise<SaveResult> {
  const { data: prev, error: pe } = await db.from("premium_subscriptions")
    .select("id,user_id,user_deleted_at,status,expires_at,apple_signed_at,apple_last_transaction_id,revoked_at").eq("apple_original_transaction_id", a.originalTransactionId).maybeSingle();
  if (pe) throw fail("premium_subscriptions", pe);
  const uid = userId?.toLowerCase() ?? null;
  if (prev && uid && ((prev.user_id && String(prev.user_id).toLowerCase() !== uid) || prev.user_deleted_at)) return { ok: false, error: "owned_by_other_account" };
  const owner = prev?.user_id ? String(prev.user_id).toLowerCase() : uid;
  // build 201: een afgespeelde of omgekeerde Apple-boodschap mag een ingetrokken of verlopen abonnement niet terugzetten
  const g = appleSubGuard(prev, { status: a.status, expires_at: a.expires_at, signedAt: a.signedAt, transactionId: a.transactionId, purchasedAt: a.purchasedAt });
  if (!g.accept) {
    // alleen het account koppelen als de rij er nog geen had (apple_verify na een notificatie); verder niets veranderen
    if (prev && uid && !prev.user_id) {
      const { error: le } = await db.from("premium_subscriptions").update({ user_id: uid, claimed_at: nowIso, updated_at: nowIso }).eq("id", prev.id);
      if (le) throw fail("premium_subscriptions", le);
    }
    return { ok: true, id: prev.id, userId: owner, mirror: await mirror(db, owner), ignored: g.reason };
  }
  const trialUntil = a.status === "trialing" ? a.expires_at : null;
  const row: Record<string, unknown> = {
    provider: "apple", plan: a.plan, status: a.status, will_renew: a.status === "canceled" || a.status === "expired" || a.status === "revoked" ? false : a.will_renew,
    expires_at: a.expires_at, trial_until: trialUntil, mode: a.environment,
    access_until: accessUntil({ status: a.status, expires_at: a.expires_at, trial_until: trialUntil, grace_until: a.grace_until ?? null }, s.grace_days),
    apple_original_transaction_id: a.originalTransactionId, apple_product_id: a.productId, user_id: owner, updated_at: nowIso,
    canceled_at: a.status === "canceled" ? nowIso : undefined,
  };
  // build 201: laatst geaccepteerde ondertekening en transactie; het moment van intrekken (nodig om een echt nieuwe aankoop te herkennen)
  if (a.signedAt) row.apple_signed_at = a.signedAt;
  if (a.transactionId) row.apple_last_transaction_id = a.transactionId;
  if (a.status === "revoked") { if (prev?.status !== "revoked") row.revoked_at = a.revokedAt ?? nowIso; }
  else if (prev?.status === "revoked") row.revoked_at = null;
  if (!prev) row.started_at = nowIso;
  if (prev && uid && !prev.user_id) row.claimed_at = nowIso;
  const { data, error } = await db.from("premium_subscriptions").upsert(row, { onConflict: "apple_original_transaction_id" }).select("id").single();
  if (error) throw fail("premium_subscriptions", error);
  if (owner && a.trial) await markTrial(db, owner, "apple", data.id);
  return { ok: true, id: data.id, userId: owner, mirror: await mirror(db, owner) };
}
/** Laatste bekende status van een Apple-abonnement (voor notificaties zonder transactie-info). */
export async function appleSubOf(db: Db, orig: string) {
  const { data, error } = await db.from("premium_subscriptions").select(SUB_COLUMNS).eq("apple_original_transaction_id", orig).maybeSingle();
  if (error) throw fail("premium_subscriptions", error);
  return data as (SubRow & { user_id: string | null }) | null;
}

/** build 187: na een mislukte betaling nooit meer toegang dan de respijt vanaf nu (de periode in de database kan al verlengd zijn). */
export function capGrace(until: string | null, graceDays: number, nowIso: string): string | null {
  const cap = Date.parse(nowIso) + graceDays * 86_400_000;
  const u = until ? Date.parse(until) : NaN;
  return Number.isFinite(u) && u <= cap ? until : new Date(cap).toISOString();
}
/** Status van een Stripe-abonnement zetten zonder het hele object (invoice.payment_failed: vangnet). */
export async function markPastDue(db: Db, s: PremiumSettings, stripeSubId: string, nowIso = new Date().toISOString()) {
  const { data, error } = await db.from("premium_subscriptions").select("id,user_id,status,expires_at").eq("stripe_subscription_id", stripeSubId).maybeSingle();
  if (error) throw fail("premium_subscriptions", error);
  if (!data || !["active", "canceled"].includes(data.status)) return "skipped";
  const { error: ue } = await db.from("premium_subscriptions").update({
    status: "past_due", access_until: capGrace(accessUntil({ status: "past_due", expires_at: data.expires_at }, s.grace_days), s.grace_days, nowIso), updated_at: nowIso,
  }).eq("id", data.id);
  if (ue) throw fail("premium_subscriptions", ue);
  return await mirror(db, data.user_id);
}

/** Betaalde factuur vastleggen (premium_payments, idempotent op de factuur-id). */
export async function savePayment(db: Db, p: PremiumPayment): Promise<boolean> {
  const { data: sub } = await db.from("premium_subscriptions").select("id,user_id,plan").eq("stripe_subscription_id", p.subscriptionId).maybeSingle();
  const { error } = await db.from("premium_payments").upsert({
    id: p.id, subscription_id: sub?.id ?? null, user_id: sub?.user_id ?? null, plan: sub?.plan ?? null, amount: p.amount, currency: p.currency,
    tax_amount: p.taxAmount, billing_reason: p.billingReason, mode: p.mode, paid_at: p.paidAt, payment_intent: p.paymentIntent,
  }, { onConflict: "id", ignoreDuplicates: true });
  if (error && error.code !== "23503") throw fail("premium_payments", error);
  return true;
}
export async function savePaymentDetails(db: Db, paymentIntent: string, d: { chargeId: string | null; fee: number | null; net: number | null }) {
  const patch: Record<string, unknown> = {};
  if (d.chargeId) patch.charge_id = d.chargeId;
  if (d.fee !== null) patch.fee = d.fee;
  if (d.net !== null) patch.net_amount = d.net;
  if (!Object.keys(patch).length) return;
  const { error } = await db.from("premium_payments").update(patch).eq("payment_intent", paymentIntent);
  if (error) throw fail("premium_payments", error);
}
/** Terugbetaling van een abonnementsbetaling: bedrag bijhouden. false = geen abonnementsbetaling. */
export async function refundPayment(db: Db, paymentIntent: string, amountRefunded: number, nowIso = new Date().toISOString()): Promise<boolean> {
  const { data, error } = await db.from("premium_payments").update({ refunded_amount: amountRefunded, refunded_at: nowIso })
    .eq("payment_intent", paymentIntent).select("id");
  if (error) throw fail("premium_payments", error);
  return (data ?? []).length > 0;
}

export type RevokeSubResult = { found: boolean; stripeSubscriptionId: string | null; already: boolean; mirror: string };
/**
 * Build 201: een VOLLEDIGE terugbetaling of een chargeback (dispute) van een abonnementsbetaling trekt het abonnement in:
 * de rij gaat naar status 'revoked' (geen toegang meer, verlengt niet), daarna de spiegel in account_plans (een gekochte of
 * cadeau-Lifetime blijft: bingr_premium_mirror raakt alleen een abonnementsspiegel). Idempotent. De betaling wordt
 * gevonden via de PaymentIntent in premium_payments; onbekend = found false (geen abonnementsbetaling). Het opzeggen bij
 * Stripe zelf doet de aanroeper (stripe-webhook) met `stripeSubscriptionId`.
 */
export async function revokeSubByPayment(db: Db, paymentIntent: string, nowIso = new Date().toISOString()): Promise<RevokeSubResult> {
  const { data: pay, error } = await db.from("premium_payments").select("id,subscription_id").eq("payment_intent", paymentIntent).limit(1);
  if (error) throw fail("premium_payments", error);
  const subId = pay?.[0]?.subscription_id;
  if (!pay?.length || subId === null || subId === undefined) return { found: !!pay?.length, stripeSubscriptionId: null, already: false, mirror: "no_subscription" };
  const { data: sub, error: se } = await db.from("premium_subscriptions").select("id,user_id,status,provider,stripe_subscription_id").eq("id", subId).maybeSingle();
  if (se) throw fail("premium_subscriptions", se);
  if (!sub) return { found: true, stripeSubscriptionId: null, already: false, mirror: "no_subscription" };
  const already = sub.status === "revoked";
  if (!already) {
    const { error: ue } = await db.from("premium_subscriptions").update({
      status: "revoked", will_renew: false, access_until: null, canceled_at: nowIso, updated_at: nowIso,
    }).eq("id", sub.id);
    if (ue) throw fail("premium_subscriptions", ue);
  }
  return {
    found: true, stripeSubscriptionId: sub.provider === "stripe" ? String(sub.stripe_subscription_id ?? "") || null : null, already,
    mirror: await mirror(db, sub.user_id ?? null),
  };
}

/**
 * Build 201: intrekken (revokeSubByPayment) en daarna het abonnement bij Stripe opzeggen via `cancel` (null = geen sleutel).
 * 404 = al opzegd of weg: goed. Een andere fout gooit, zodat Stripe het event opnieuw stuurt (alles is idempotent).
 */
export async function revokePremiumPayment(db: Db, paymentIntent: string, label: string,
  cancel: ((stripeSubscriptionId: string) => Promise<{ ok: boolean; status: number }>) | null, nowIso = new Date().toISOString()): Promise<string> {
  const r = await revokeSubByPayment(db, paymentIntent, nowIso);
  if (!r.found || !r.stripeSubscriptionId) return `${label}_no_sub`;
  if (!cancel) return `${label}_no_key`;
  const x = await cancel(r.stripeSubscriptionId);
  if (!x.ok && x.status !== 404) throw new Error("subscription_cancel");
  return label;
}

/** Gast-abonnement claimen met het token (bingr_premium_claim). */
export async function claimSubToken(db: Db, userId: string, token: string): Promise<string> {
  const { data, error } = await db.rpc("bingr_premium_claim", { p_user: userId, p_token_hash: await sha256Hex(token) });
  if (error) throw fail("bingr_premium_claim", error);
  return String((data as { result?: string } | null)?.result ?? "invalid");
}
export async function claimSubByEmail(db: Db, userId: string): Promise<number> {
  const { data, error } = await db.rpc("bingr_premium_claim_email", { p_user: userId });
  if (error) throw fail("bingr_premium_claim_email", error);
  return Number((data as { claimed?: number } | null)?.claimed ?? 0);
}

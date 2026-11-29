// Build 201: een proef (Stripe-abonnement met trialing) kan niet herhaald worden met verwijderen en opnieuw aanmelden, een
// ander e-mailadres met dezelfde kaart, of een gastcheckout. Het register (premium_trial_register) bewaart alleen hashes
// (genormaliseerd e-mailadres, Stripe-kaartvingerafdruk) en blijft staan als het account verwijderd wordt; een rij komt er
// alleen bij een daadwerkelijk gestarte proef. Pure helpers hier, de database-stap is bingr_premium_trial_check.
// Nooit loggen: e-mailadressen, hashes, vingerafdrukken, abonnements-id's van klanten.
import { stripe, stripeError } from "./stripe.ts";

// deno-lint-ignore no-explicit-any
type Db = any;
// deno-lint-ignore no-explicit-any
type Obj = Record<string, any>;

/** Kaartvingerafdruk (card.fingerprint) uit een Stripe-abonnement met default_payment_method uitgeklapt; anders null. */
export function fingerprintOf(sub: Obj | null | undefined): string | null {
  const pm = sub?.default_payment_method;
  const fp = pm && typeof pm === "object" ? pm.card?.fingerprint : null;
  return typeof fp === "string" && /^[A-Za-z0-9]{6,64}$/.test(fp) ? fp : null;
}

export type TrialVerdict = "new" | "same" | "repeat" | "invalid";
export type TrialGuard = (sub: { stripe_subscription_id: string; userId: string | null }) => Promise<"ok" | "repeat">;

/**
 * Guard voor saveStripeSub: bij een nieuwe proef het register raadplegen (e-mail en kaart). Bij "repeat" zegt de guard het
 * abonnement meteen op bij Stripe (er is nog niets betaald; DELETE = annuleren, klantgegevens blijven) en geeft "repeat"
 * terug: saveStripeSub legt het abonnement dan zonder proef en zonder toegang vast. `email` alleen voor een gast.
 * Een mislukte kaartopvraag (fingerprint) is geen reden om de proef te weigeren (alleen het adres telt dan).
 * `cancel` mislukt (niet 404) = fout, zodat Stripe het event opnieuw stuurt (alles is idempotent).
 */
export function trialGuard(db: Db, key: string | null, opts: { email?: string | null } = {},
  cancel?: (id: string) => Promise<{ ok: boolean; status: number }>): TrialGuard {
  return async (sub) => {
    let fp: string | null = null;
    if (key) {
      try {
        const r = await stripe(key, "GET", `subscriptions/${sub.stripe_subscription_id}`, [["expand[]", "default_payment_method"]], { timeoutMs: 8000 });
        if (r.ok) fp = fingerprintOf(r.body);
        else console.error("trial guard stripe", stripeError(r));
      } catch (e) { console.error("trial guard stripe", e instanceof Error ? e.name : "fout"); }
    }
    const { data, error } = await db.rpc("bingr_premium_trial_check", {
      p_user: sub.userId, p_email: opts.email ?? null, p_fingerprint: fp, p_stripe_sub: sub.stripe_subscription_id,
    });
    if (error) { console.error("bingr_premium_trial_check", error.code ?? "fout"); return "ok"; } // een storing mag nooit een betaling blokkeren
    if (String(data) !== "repeat") return "ok";
    const c = cancel ?? (key ? async (id: string) => {
      const x = await stripe(key, "DELETE", `subscriptions/${id}`, [], { timeoutMs: 8000 });
      return { ok: x.ok, status: x.status };
    } : null);
    if (c) {
      const x = await c(sub.stripe_subscription_id);
      if (!x.ok && x.status !== 404) throw new Error("trial_cancel");
    }
    return "repeat";
  };
}

// Verwerking van één App Store Server Notification V2 (signedPayload), gedeeld door de functie apple-notify (Apple stuurt
// hem zelf) en de inhaalronde in apple-sales (Notification History van de App Store Server API: meldingen die Apple niet
// kon afleveren). Idempotent: elke notificationUUID wordt één keer verwerkt (billing_apple_events).
// Logs: alleen het type en het resultaat; nooit transactie-id's, account-id's of bedragen.
import { APPLE_BUNDLE_ID, appleEnvironment, checkTransaction, decideNotification, isAppleTxId, notificationId, wrongAppId } from "./apple.ts";
import { verifyAppleJws } from "./apple_jws.ts";
import { notifyDone, notifySeen, restoreApple, revokeApple } from "./apple_store.ts";
import { appleAccountToken, appleNotifyStatus, appleProduct, isTestUser } from "./premium.ts";
import { saveAppleSub } from "./premium_store.ts";
import { loadSettings } from "./lifetime_store.ts";

// deno-lint-ignore no-explicit-any
type Db = any;

// Build 181 (Bingr Premium, docs/ACCOUNT.md "Build 181" §7): notificaties van de drie abonnementen werken
// premium_subscriptions bij (status, expires_at, will_renew, grace) en daarna de spiegel in account_plans. Onbekende
// originalTransactionId = rij zonder account (wacht op apple_verify). Geeft null als het geen abonnement is.
const msToIso = (v: unknown) => (Number.isFinite(Number(v)) && Number(v) > 0 ? new Date(Number(v)).toISOString() : null);
// deno-lint-ignore no-explicit-any
async function premiumNotify(admin: Db, p: Record<string, any>): Promise<string | null> {
  const data = p?.data;
  if (!data || data.bundleId !== APPLE_BUNDLE_ID || typeof data.signedTransactionInfo !== "string") return null;
  const t = await verifyAppleJws(data.signedTransactionInfo);
  if (!t.ok) return null;
  const k = appleProduct(t.payload);
  if (k.kind !== "subscription") return null;
  const type = String(p.notificationType ?? "");
  const st = appleNotifyStatus(type, typeof p.subtype === "string" ? p.subtype : null);
  if (st === "ignore") return "premium_ignore";
  let willRenew = true, grace: string | null = null;
  if (typeof data.signedRenewalInfo === "string") {
    const r = await verifyAppleJws(data.signedRenewalInfo);
    if (r.ok) {
      willRenew = Number(r.payload.autoRenewStatus) === 1;
      const g = Number(r.payload.gracePeriodExpiresDate);
      if (Number.isFinite(g) && g > 0) grace = new Date(g).toISOString();
    }
  }
  let status = st;
  if (st === "active") status = k.status === "revoked" ? "revoked" : k.status === "trialing" ? "trialing" : willRenew ? "active" : "canceled";
  if (st === "canceled") willRenew = false;
  const orig = t.payload.originalTransactionId ?? t.payload.transactionId;
  if (!isAppleTxId(orig)) return "premium_bad_transaction";
  const s = await loadSettings(admin);
  // build 187: de app geeft het account-id mee als appAccountToken; bestaat dat account, dan koppelen we het abonnement nu al
  // (ook als de app de aankoop zelf niet kon doorgeven). Een onbekend of verwijderd account blijft een rij zonder account.
  let linkTo: string | null = null;
  const tok = appleAccountToken(t.payload);
  if (tok) {
    const { data: u, error: ue } = await admin.auth.admin.getUserById(tok);
    if (!ue && u?.user?.id) linkTo = u.user.id;
  }
  const r = await saveAppleSub(admin, s.premium, {
    originalTransactionId: String(orig), productId: String(t.payload.productId), plan: k.plan, status, expires_at: k.expires_at,
    trial: k.trial, will_renew: willRenew, grace_until: grace, environment: appleEnvironment(t.payload.environment),
    // build 201: volgorde bewaken (een oudere notificatie of afgespeelde boodschap zet een ingetrokken/verlopen rij niet terug)
    transactionId: isAppleTxId(t.payload.transactionId) ? t.payload.transactionId : null,
    signedAt: msToIso(p.signedDate) ?? msToIso(t.payload.signedDate), purchasedAt: msToIso(t.payload.purchaseDate),
    revokedAt: msToIso(t.payload.revocationDate) ?? (status === "revoked" ? msToIso(p.signedDate) : null),
  }, linkTo);
  if (r.ok && r.ignored) return `premium_ignored_${r.ignored}`;
  return r.ok ? `premium_${status}_${r.userId ? r.mirror : "unlinked"}` : "premium_owned";
}

export type NotifyOutcome = { ok: true; result: string; type: string } | { ok: false; status: 400 | 500; error: "bad_signature" | "server_error"; type?: string };

/** Verwerkt de signedPayload van een notificatie. 400 = ongeldige handtekening, 500 = fout bij ons (Apple probeert het later opnieuw). */
export async function processNotification(admin: Db, signedPayload: unknown): Promise<NotifyOutcome> {
  const v = await verifyAppleJws(signedPayload);
  if (!v.ok) { console.log("apple-notify: handtekening", v.error); return { ok: false, status: 400, error: "bad_signature" }; }
  const d = decideNotification(v.payload);
  const id = notificationId(v.payload);
  try {
    if (id && await notifySeen(admin, id)) { console.log("apple-notify", d.type, "al verwerkt"); return { ok: true, result: "duplicate", type: d.type }; }
    let result: string;
    // een notificatie van een andere app (Production: appAppleId) tellen we niet; 200, Apple hoeft het niet opnieuw te proberen
    if (wrongAppId(v.payload)) result = "ignore_wrong_app_id";
    else {
      const pr = d.kind === "test" ? null : await premiumNotify(admin, v.payload);
      if (pr) result = pr;
      else if (d.kind === "test") result = "test";
      else if (d.kind === "ignore") result = `ignore_${d.reason}`;
      else {
        const t = await verifyAppleJws(d.signedTransaction);
        const c = t.ok ? checkTransaction(t.payload) : null;
        // een ingetrokken transactie heeft revocationDate: dat is hier juist de bedoeling, dus alleen app en product tellen
        if (!t.ok) result = `bad_transaction_${t.error}`;
        else if (!c || (!c.ok && c.error !== "revoked")) result = `ignore_${c && !c.ok ? c.error : "bad_transaction"}`;
        else if (d.kind === "restore") {
          // REFUND_REVERSED: alleen met een geldige transactie zonder revocationDate; testaccount-regel als bij apple_verify
          if (!c || !c.ok) result = `ignore_${c && !c.ok ? c.error : "bad_transaction"}`;
          else {
            let testUser = false;
            if (c.tx.environment === "test") {
              const row = await admin.from("billing_purchases").select("user_id").eq("apple_original_transaction_id", c.tx.originalTransactionId).maybeSingle();
              const uid = row?.data?.user_id;
              if (uid) testUser = isTestUser((await loadSettings(admin)).premium, String(uid));
            }
            const r = await restoreApple(admin, c.tx, new Date().toISOString(), { testUser });
            result = !r.found ? "unknown_purchase" : r.restored ? "refund_reversed" : `reversed_${r.reason ?? "kept"}`;
          }
        } else {
          const p = t.payload;
          const r = await revokeApple(admin, { originalTransactionId: String(p.originalTransactionId ?? p.transactionId), transactionId: String(p.transactionId) });
          result = !r.found ? "unknown_purchase" : r.downgraded ? "refunded_free" : `refunded_${r.reason ?? "kept"}`;
        }
      }
    }
    if (id) await notifyDone(admin, id, d.type, result);
    console.log("apple-notify", d.type, result);
    return { ok: true, result, type: d.type };
  } catch (e) {
    console.error("apple-notify", d.type, e instanceof Error ? e.message.slice(0, 80) : "fout");
    return { ok: false, status: 500, error: "server_error", type: d.type };
  }
}

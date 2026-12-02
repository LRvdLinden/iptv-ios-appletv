// Bingr build 167: App Store Server Notifications V2 (POST /functions/v1/apple-notify, verify_jwt uit: Apple stuurt geen
// JWT). Deze URL vult Léon in App Store Connect in (App → App-informatie → App Store Server Notifications, Productie en
// Sandbox, versie 2). Contract in docs/ACCOUNT.md, "Build 167: alleen Lifetime" → "Apple-aankoop verwerken".
//   Body {signedPayload}: JWS van Apple, gecontroleerd zoals bij billing apple_verify (_shared/apple_jws.ts: x5c-keten tot
//   Apple Root CA - G3, ES256), daarna de transactie erin (signedTransactionInfo) op dezelfde manier.
//   REFUND / REVOKE (bundle nl.lrvdlinden.bingr, product nl.lrvdlinden.bingr.lifetime) -> aankoop 'refunded' en een gekochte
//   Lifetime terug naar Gratis (zoals een terugbetaling via Stripe). Andere types (o.a. TEST, CONSUMPTION_REQUEST) -> 200.
//   Elke notificatie één keer (notificationUUID in billing_apple_events). Antwoord 200 {received:true, result}; ongeldige
//   handtekening 400; fout bij ons 500. Volgens Apple laat elke 40x of 50x Apple opnieuw proberen (Production: 5 keer, na 1, 12,
//   24, 48 en 72 uur; Sandbox: één poging). Meldingen die zo toch gemist zijn, haalt apple-sales (action "notifications") op
//   met Get Notification History (App Store Server API) en verwerkt dezelfde code (_shared/apple_notify.ts).
//   Een Production-notificatie met een andere appAppleId dan onze app (_shared/apple.ts APPLE_APP_ID) wordt genegeerd.
// Logs: alleen het type en het resultaat; nooit transactie-id's, account-id's of bedragen.
import { createClient } from "jsr:@supabase/supabase-js@2";
import { processNotification } from "../_shared/apple_notify.ts";

const admin = createClient(Deno.env.get("SUPABASE_URL")!, Deno.env.get("SUPABASE_SERVICE_ROLE_KEY")!, {
  auth: { autoRefreshToken: false, persistSession: false },
});
const json = (body: unknown, status = 200) => new Response(JSON.stringify(body), { status, headers: { "Content-Type": "application/json" } });

Deno.serve(async (req) => {
  if (req.method !== "POST") return json({ error: "method_not_allowed" }, 405);
  const raw = await req.text().catch(() => "");
  if (raw.length > 128 * 1024) return json({ error: "too_large" }, 413);
  let body: Record<string, unknown>;
  try { body = JSON.parse(raw); } catch { return json({ error: "bad_json" }, 400); }
  const o = await processNotification(admin, body?.signedPayload);
  return o.ok ? json({ received: true, result: o.result }) : json({ error: o.error }, o.status);
});

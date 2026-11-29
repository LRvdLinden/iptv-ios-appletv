// Build 200: accounts zonder plan (contract in docs/ACCOUNT.md, "Build 200: accounts zonder plan"). Een account dat een plan
// nodig heeft (bingr_admin_access = no_plan) maar geen Lifetime of abonnement heeft, krijgt mail 1 (24 uur na het moment
// waarop het een plan nodig kreeg), mail 2 (40 uur, minstens 16 uur na mail 1) en wordt na 48 uur (minstens 8 uur na mail 2)
// verwijderd. De keuze van de stap en wie in aanmerking komt staat in de database (bingr_no_plan_state, supabase/schema.sql);
// deze functie verstuurt en verwijdert. Verwijderen staat standaard AAN (automatisch, afspraak van Léon 29-11-2026) (app_settings.no_plan.deletion; uit = dan telt de functie
// alleen wat er verwijderd zou worden). Elke ronde controleert alles opnieuw, ook vlak voor het verwijderen.
//
// POST /functions/v1/no-plan met JSON {action, …}:
//   cron {}  (header x-no-plan-secret = NO_PLAN_CRON_SECRET; pg_cron bingr-no-plan, elk uur)
//        -> {ok, mail, mail1, mail2, failed, retry, deleted, would_delete, deletion}
//   admin_preview {stage?: "mail1"|"mail2", lang?: "nl"|"en", older?: bool} -> {subject, html}
//   admin_test {to, stage?, lang?: nl|en|both} -> {ok, sent}   (header x-no-plan-admin = NO_PLAN_ADMIN_SECRET; onderwerp "[Test] …")
//   Aantallen, lijst en schakelaars staan in de database (RPC's bingr_admin_no_plan_*), niet in deze functie.
// Logs: alleen tellingen en foutcodes; nooit e-mailadressen, namen, account-id's of geheimen.
import { createClient } from "jsr:@supabase/supabase-js@2";
import { mailErrorCode, smtpConfigured, smtpFrom, transport } from "../_shared/mail.ts";
import { createdYesterday, isEmail, type Lang, langFor, perRun, sameSecret, smtpTemporary } from "./logic.ts";
import { renderNoPlanMail, type Stage } from "./mail.ts";

const env = (k: string) => Deno.env.get(k) ?? "";
const admin = createClient(env("SUPABASE_URL"), env("SUPABASE_SERVICE_ROLE_KEY"), { auth: { autoRefreshToken: false, persistSession: false } });
const BUDGET_MS = 100_000;
const PAUSE_MS = Math.max(0, Math.min(5000, Number(env("NO_PLAN_MAIL_PAUSE_MS") || 300) || 0));
const REPLY_TO = "Bingr Support <support@bingr.online>";
const json = (body: unknown, status = 200) =>
  new Response(JSON.stringify(body), { status, headers: { "Content-Type": "application/json", "Cache-Control": "no-store" } });
const sleep = (ms: number) => new Promise((r) => setTimeout(r, ms));
const randomId = () => Array.from(crypto.getRandomValues(new Uint8Array(12)), (b) => b.toString(16).padStart(2, "0")).join("");

async function rpc<T>(name: string, args: Record<string, unknown> = {}): Promise<T> {
  const { data, error } = await admin.rpc(name, args);
  if (error) throw new Error(`${name}: ${error.code ?? "fout"}`);
  return data as T;
}

type Recipient = { id: string; email: string; lang: string | null; country: string | null; first_name: string | null; created_at: string };
type Totals = { sent: number; failed: number; retry: number; errors: Record<string, number> };

/** Eén batch mails van één stap. Een tijdelijke SMTP-fout stopt de batch (de rest wordt later opnieuw geclaimd). */
async function sendStage(stage: Stage, n: number, deadline: number): Promise<Totals> {
  const t: Totals = { sent: 0, failed: 0, retry: 0, errors: {} };
  if (n <= 0) return t;
  const items = await rpc<Recipient[]>("bingr_no_plan_claim", { p_stage: stage, p_batch: n });
  if (!(items ?? []).length) return t;
  const sent: string[] = [], failed: string[] = [], codes: string[] = [], retry: string[] = [];
  const mailer = transport("no-plan"), year = new Date().getFullYear();
  let stop = false;
  try {
    for (const u of items) {
      if (stop || Date.now() > deadline) { retry.push(u.id); stop = true; continue; }
      try {
        const m = renderNoPlanMail({
          stage, lang: langFor(u.lang, u.country), firstName: u.first_name ?? undefined,
          yesterday: createdYesterday(Date.parse(u.created_at), Date.now()), year,
        });
        await mailer.sendMail({
          from: smtpFrom(), replyTo: REPLY_TO, to: u.email, subject: m.subject, html: m.html, text: m.text,
          headers: { "X-Bingr-Mail": `no-plan-${stage}` }, messageId: `<bingr-no-plan-${stage}.${randomId()}@bingr.online>`, date: new Date(),
        });
        sent.push(u.id); t.sent++;
      } catch (err) {
        const code = mailErrorCode(err);
        t.errors[code] = (t.errors[code] ?? 0) + 1;
        if (smtpTemporary(err)) { retry.push(u.id); t.retry++; stop = true; } else { failed.push(u.id); codes.push(code); t.failed++; }
      }
      if (PAUSE_MS) await sleep(PAUSE_MS);
    }
  } finally {
    try { mailer.close(); } catch { /* stil */ }
    const { error } = await admin.rpc("bingr_no_plan_mark", { p_stage: stage, p_sent: sent, p_failed: failed, p_codes: codes, p_retry: retry });
    if (error) console.error("no-plan mark", stage, error.code ?? "fout");
  }
  return t;
}

/** Het account verwijderen zoals device-auth delete_account: profielfoto's, daarna de gebruiker (alle tabellen gaan mee via
 *  on delete cascade; aankopen blijven zonder koppeling aan het account, zie docs/ACCOUNT.md "Bewaarplicht"). */
async function deleteAccount(id: string): Promise<boolean> {
  for (let i = 0; i < 20; i++) {
    const { data: files, error: le } = await admin.storage.from("avatars").list(id, { limit: 1000 });
    if (le || !files?.length) break;
    const { error: re } = await admin.storage.from("avatars").remove(files.map((f) => `${id}/${f.name}`));
    if (re) break;
  }
  const { error } = await admin.auth.admin.deleteUser(id);
  if (error) { console.error("no-plan delete", error.status ?? "fout"); return false; }
  return true;
}

async function cron(): Promise<Response> {
  const started = Date.now();
  const s = await rpc<Record<string, unknown>>("bingr_no_plan_settings");
  const n = perRun(s.per_run), mailOn = s.mail === true, deletion = s.deletion === true;
  const out = { mail1: 0, mail2: 0, failed: 0, retry: 0 };
  const smtp = smtpConfigured();
  if (mailOn && smtp) {
    // mail 2 eerst (heeft een deadline); wat daarvan over is, is voor mail 1
    const deadline = started + BUDGET_MS;
    const m2 = await sendStage("mail2", n, deadline);
    const m1 = await sendStage("mail1", n - m2.sent - m2.failed - m2.retry, deadline);
    out.mail2 = m2.sent; out.mail1 = m1.sent; out.failed = m2.failed + m1.failed; out.retry = m2.retry + m1.retry;
    const errors: Record<string, number> = { ...m2.errors };
    for (const [k, v] of Object.entries(m1.errors)) errors[k] = (errors[k] ?? 0) + v;
    if (Object.keys(errors).length) console.log("no-plan mailfouten", JSON.stringify(errors));
  } else if (mailOn && !smtp) {
    console.error("no-plan: SMTP niet ingesteld");
  }
  // verwijderen: alleen als het aan staat; elk account vlak ervoor nog eens controleren (een plan tussentijds stopt alles)
  let deleted = 0, skipped = 0;
  if (deletion) {
    const ids = await rpc<string[]>("bingr_no_plan_delete_due", { p_batch: Number(s.delete_per_run ?? 25) || 25 });
    for (const id of ids ?? []) {
      if (Date.now() - started > 140_000) break;
      if (!(await rpc<boolean>("bingr_no_plan_delete_check", { p_user: id }))) { skipped++; continue; }
      if (await deleteAccount(id)) deleted++;
    }
  }
  const log = await rpc<{ dry_run: boolean; would_delete: number }>("bingr_no_plan_run_log", {
    p_mail1: out.mail1, p_mail2: out.mail2, p_failed: out.failed, p_deleted: deleted,
  });
  const res = { ok: true, mail: mailOn && smtp, ...out, deleted, skipped, would_delete: log?.would_delete ?? 0, deletion };
  console.log("no-plan cron", JSON.stringify(res));
  return json(res);
}

async function adminAction(action: string, body: Record<string, unknown>): Promise<Response> {
  const stage: Stage = body.stage === "mail2" ? "mail2" : "mail1";
  if (action === "admin_preview") {
    const m = renderNoPlanMail({ stage, lang: body.lang === "en" ? "en" : "nl", firstName: "Alex", yesterday: body.older === true ? false : true, test: true });
    return json({ subject: m.subject, html: m.html });
  }
  const to = typeof body.to === "string" ? body.to.trim() : "";
  if (!isEmail(to)) return json({ error: "bad_email" }, 400);
  if (!smtpConfigured()) return json({ error: "smtp_not_configured" }, 503);
  const langs: Lang[] = body.lang === "nl" || body.lang === "en" ? [body.lang] : ["nl", "en"];
  const mailer = transport("no-plan");
  try {
    for (const lang of langs) {
      const m = renderNoPlanMail({ stage, lang, firstName: "Alex", test: true });
      await mailer.sendMail({
        from: smtpFrom(), replyTo: REPLY_TO, to, subject: m.subject, html: m.html, text: m.text,
        headers: { "X-Bingr-Mail": `no-plan-${stage}-test` }, messageId: `<bingr-no-plan-test.${randomId()}@bingr.online>`, date: new Date(),
      });
    }
  } catch (e) {
    console.error("no-plan test", mailErrorCode(e));
    return json({ error: "smtp_error", code: mailErrorCode(e) }, 502);
  } finally { try { mailer.close(); } catch { /* stil */ } }
  return json({ ok: true, sent: langs.length });
}

Deno.serve(async (req) => {
  if (req.method !== "POST") return json({ error: "method_not_allowed" }, 405);
  const text = await req.text().catch(() => "");
  if (text.length > 10_000) return json({ error: "too_large" }, 413);
  let body: Record<string, unknown> = {};
  try { const b = text.trim() ? JSON.parse(text) : {}; if (b && typeof b === "object" && !Array.isArray(b)) body = b; else return json({ error: "bad_json" }, 400); }
  catch { return json({ error: "bad_json" }, 400); }
  const action = String(body.action ?? "");
  try {
    if (action === "cron") {
      if (!sameSecret(req.headers.get("x-no-plan-secret"), env("NO_PLAN_CRON_SECRET"))) return json({ error: "forbidden" }, 403);
      return await cron();
    }
    if (action === "admin_preview" || action === "admin_test") {
      if (!sameSecret(req.headers.get("x-no-plan-admin"), env("NO_PLAN_ADMIN_SECRET"))) return json({ error: "forbidden" }, 403);
      return await adminAction(action, body);
    }
    return json({ error: "unknown_action" }, 400);
  } catch (e) {
    console.error("no-plan", action, e instanceof Error ? e.message : "fout");
    return json({ error: "server_error" }, 500);
  }
});

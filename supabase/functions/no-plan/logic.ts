// Build 200, functie no-plan: accounts zonder plan krijgen twee mails en worden daarna verwijderd (contract in
// docs/ACCOUNT.md, "Build 200: accounts zonder plan"). Pure hulpjes, getest in no_plan_test.ts met de gedeelde gevallen van
// docs/no_plan_cases.json; de database (bingr_no_plan_stage in supabase/schema.sql) kiest de stap met dezelfde regels.
// Geheim vergelijken, e-mailvorm en SMTP-fouten komen uit newsletter/logic.ts (geen afhankelijkheden).
export { sameSecret, smtpTemporary, validEmail as isEmail } from "../newsletter/logic.ts";

export type Lang = "nl" | "en";
export type Status = "none" | "busy" | "failed" | "sent";
export type Stage = "new" | "mail1" | "wait_mail2" | "mail2" | "wait_delete" | "delete" | "hold" | "busy" | "failed";

const H = 3_600_000;
export const MAIL1_AFTER_H = 24, MAIL2_AFTER_H = 40, DELETE_AFTER_H = 48, MAIL2_GAP_H = 16, DELETE_GAP_H = 8;

export type StageInput = { since: number; m1: Status; m1At: number | null; m2: Status; m2At: number | null; hold: boolean; now: number };
/** Welke stap een account nu is. Nieuw account: mail 1 na 24 uur, mail 2 na 40 uur, verwijderen na 48 uur. Een account dat al
 *  langer zonder plan is, doorloopt dezelfde stappen vanaf mail 1: mail 2 minstens 16 uur na mail 1, verwijderen minstens 8 uur
 *  na mail 2. Zonder verzonden mail 2 nooit verwijderen; een blijvend mislukte mail stopt het account. */
export function stageOf(i: StageInput): Stage {
  if (i.since > i.now - MAIL1_AFTER_H * H) return "new";
  if (i.m1 === "failed" || i.m2 === "failed") return "failed";
  if (i.m1 !== "sent" || i.m1At == null) return i.m1 === "busy" ? "busy" : "mail1";
  if (i.m2 !== "sent" || i.m2At == null) {
    if (i.m2 === "busy") return "busy";
    return i.now >= i.m1At + MAIL2_GAP_H * H && i.now >= i.since + MAIL2_AFTER_H * H ? "mail2" : "wait_mail2";
  }
  if (i.hold) return "hold";
  return i.now >= i.m2At + DELETE_GAP_H * H && i.now >= i.since + DELETE_AFTER_H * H ? "delete" : "wait_delete";
}

/** Taal van de mail, conservatief: de opgeslagen taal van het account (nl* = Nederlands, elke andere taal = Engels); zonder
 *  taal alleen het land Nederland (NL) = Nederlands; anders Engels. */
export function langFor(lang: unknown, country: unknown): Lang {
  const l = typeof lang === "string" ? lang.trim().toLowerCase() : "";
  if (l) return /^nl([-_]|$)/.test(l) ? "nl" : "en";
  return typeof country === "string" && country.trim().toUpperCase() === "NL" ? "nl" : "en";
}

/** "Gisteren" alleen als het account hooguit 30 uur geleden is gemaakt; bij een ouder account staat er "eerder". */
export const createdYesterday = (createdAt: number, now: number) => now - createdAt < 30 * H;

/** Aantal mails per ronde: 1-200, anders de standaard. Mail 2 (heeft een deadline) gaat voor mail 1: wat mail 2 niet gebruikt, is voor mail 1. */
export const perRun = (v: unknown, d = 50) => (Number.isInteger(v) && (v as number) >= 1 && (v as number) <= 200 ? v as number : d);

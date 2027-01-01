// Build 235 (AVG): mail met een eenmalige bevestigingslink voor "account verwijderen" of "gegevens exporteren" (zonder wachtwoord
// of als extra zekerheid). De link opent de pagina https://bingr.online/account/bevestigen/?a=<soort>#t=<token>: het token staat
// in het fragment (#), dus het gaat niet naar servers of in logs; de pagina doet pas na een klik op de knop een POST
// (confirm_account_action), zodat een mailscanner die de link alleen ophaalt niets uitvoert. Pure code, getest in account_action_test.ts.
import { button, copyLink, esc, eyebrow, footerHtml, footerText, layout, para, redBar, SITE, title, type Lang } from "./layout.ts";

export type ActionKind = "delete_account" | "export_account";
export const ACTION_KINDS: ActionKind[] = ["delete_account", "export_account"];
export const ACTION_TTL_SECONDS = 15 * 60;

export const actionUrl = (kind: ActionKind, token: string) =>
  `${SITE}/account/bevestigen/?a=${kind === "delete_account" ? "verwijderen" : "exporteren"}#t=${encodeURIComponent(token)}`;

type Texts = { subject: string; pre: string; eye: string; title: string; body: string; warn: string; cta: string; later: string; reason: string };
const T: Record<ActionKind, Record<Lang, Texts>> = {
  delete_account: {
    nl: {
      subject: "Bevestig het verwijderen van je Bingr-account",
      pre: "Met één klik verwijder je je account. Heb jij dit niet gevraagd? Negeer deze mail.",
      eye: "Account verwijderen", title: "Bevestig het verwijderen",
      body: "Je hebt gevraagd om je Bingr-account te verwijderen. Klik op de knop en bevestig op de pagina die opent.",
      warn: "Dit kan niet ongedaan worden gemaakt: profielen, bronnen, voortgang en apparaten worden gewist.",
      cta: "Naar de bevestiging", later: "De link werkt 15 minuten en één keer. Heb jij dit niet gevraagd? Dan hoef je niets te doen: er gebeurt niets zolang je niet klikt.",
      reason: "Je ontvangt deze e-mail omdat iemand is ingelogd op je Bingr-account en het verwijderen heeft aangevraagd.",
    },
    en: {
      subject: "Confirm deleting your Bingr account",
      pre: "One click deletes your account. Didn't ask for this? Ignore this email.",
      eye: "Delete account", title: "Confirm deletion",
      body: "You asked to delete your Bingr account. Click the button and confirm on the page that opens.",
      warn: "This cannot be undone: profiles, sources, progress and devices are erased.",
      cta: "Go to confirmation", later: "The link works for 15 minutes and only once. Didn't ask for this? You don't need to do anything: nothing happens unless you click.",
      reason: "You're receiving this email because someone signed in to your Bingr account and asked to delete it.",
    },
  },
  export_account: {
    nl: {
      subject: "Bevestig het downloaden van je Bingr-gegevens",
      pre: "Met één klik download je een kopie van je gegevens. Heb jij dit niet gevraagd? Negeer deze mail.",
      eye: "Gegevens downloaden", title: "Bevestig je download",
      body: "Je hebt gevraagd om een kopie van je Bingr-gegevens. Klik op de knop en bevestig op de pagina die opent.",
      warn: "Wachtwoorden, tokens en pincodes staan niet in het bestand.",
      cta: "Naar de bevestiging", later: "De link werkt 15 minuten en één keer. Heb jij dit niet gevraagd? Dan hoef je niets te doen: er gebeurt niets zolang je niet klikt.",
      reason: "Je ontvangt deze e-mail omdat iemand is ingelogd op je Bingr-account en een kopie van de gegevens heeft aangevraagd.",
    },
    en: {
      subject: "Confirm downloading your Bingr data",
      pre: "One click downloads a copy of your data. Didn't ask for this? Ignore this email.",
      eye: "Download data", title: "Confirm your download",
      body: "You asked for a copy of your Bingr data. Click the button and confirm on the page that opens.",
      warn: "Passwords, tokens and PINs are not in the file.",
      cta: "Go to confirmation", later: "The link works for 15 minutes and only once. Didn't ask for this? You don't need to do anything: nothing happens unless you click.",
      reason: "You're receiving this email because someone signed in to your Bingr account and asked for a copy of the data.",
    },
  },
};

export function renderActionMail(kind: ActionKind, lang: Lang, token: string, year?: number) {
  const t = (T[kind][lang] ?? T[kind].en), url = actionUrl(kind, token);
  const content = [
    eyebrow(t.eye), redBar("12px 0 18px"), title(t.title, "0 0 14px"), para(t.body), `<div style="height:10px"></div>`, para(t.warn),
    button(url, t.cta), copyLink(lang, url),
    `<p style="margin:22px 0 0;font-size:14px;line-height:21px;color:#b3b3b3">${esc(t.later)}</p>`,
  ].join("\n");
  return {
    subject: t.subject,
    html: layout({ lang, docTitle: t.subject, preheader: t.pre, label: "Account", contentHtml: content, footerHtml: footerHtml({ lang, reasonHtml: esc(t.reason), year }) }),
    text: [t.title, "", t.body, t.warn, "", `${t.cta}: ${url}`, "", t.later, "", footerText({ lang, reason: t.reason, year })].join("\n"),
  };
}

/** 32 willekeurige bytes als base64url (256 bit), en de SHA-256 (hex) die in de database komt. */
export function newActionToken(): string {
  return btoa(String.fromCharCode(...crypto.getRandomValues(new Uint8Array(32)))).replace(/\+/g, "-").replace(/\//g, "_").replace(/=+$/, "");
}
export async function tokenHash(token: string): Promise<string> {
  const d = await crypto.subtle.digest("SHA-256", new TextEncoder().encode(token));
  return Array.from(new Uint8Array(d), (b) => b.toString(16).padStart(2, "0")).join("");
}
/** Een token uit de pagina: alleen base64url van 43 tekens (32 bytes). */
export const validActionToken = (t: unknown): t is string => typeof t === "string" && /^[A-Za-z0-9_-]{43}$/.test(t);

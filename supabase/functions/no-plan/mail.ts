// Build 200: de twee mails voor accounts zonder plan (contract in docs/ACCOUNT.md, "Build 200: accounts zonder plan").
// Huisstijl van _shared/layout.ts, teksten van Léon (alleen aangepast voor de mailstijl). Dienstmelding over het account:
// geen reclame en geen afmeldlink (zoals de andere accountmails en de Lifetime-mail), ook zonder nieuwsbrief-opt-in.
// Pure code (getest in no_plan_test.ts).
import {
  button, copyLink, esc, eyebrow, footerHtml, footerText, greeting, greetingText, layout, para, redBar, SITE, title,
} from "../_shared/layout.ts";
import type { Lang } from "./logic.ts";

export type Stage = "mail1" | "mail2";
export type MailInput = { stage: Stage; lang: Lang; firstName?: string; yesterday?: boolean; year?: number; test?: boolean };
/** Plankeuze op bingr.online (de betaal- en planpagina); ?lang= bepaalt de taal van de pagina. */
export const planUrl = (lang: Lang) => `${SITE}/upgrade/?lang=${lang}`;

type Copy = { subject: string; preheader: string; eyebrow: string; title: string; paras: string[]; cta: string; after: string[]; sign: string; reason: string; testNote: string };

function copy(i: MailInput): Copy {
  const one = i.stage === "mail1";
  if (i.lang === "nl") {
    return one ? {
      subject: "Je Bingr-account staat klaar, kies een plan om te starten",
      preheader: "Er is nog geen plan gekozen, daardoor is Bingr voorlopig vergrendeld. Met een abonnement krijg je 3 dagen gratis proberen.",
      eyebrow: "Je account",
      title: "Je Bingr-account staat klaar",
      paras: [
        `${i.yesterday === false ? "Je hebt eerder een Bingr-account gemaakt" : "Je hebt gisteren een Bingr-account gemaakt"}, maar er is nog geen plan gekozen. Daardoor is Bingr voorlopig vergrendeld.`,
        "Start een abonnement en je krijgt 3 dagen gratis proberen. Zeg je het op vóór het afloopt, dan betaal je niets.",
      ],
      cta: "Kies een plan",
      after: [
        "Geen plan gekozen? Dan verwijderen we je account en alles wat erin staat. Je hoeft zelf niets te doen om het te laten verwijderen.",
        "Vragen? Antwoord gewoon op deze mail.",
      ],
      sign: "Het Bingr-team",
      reason: "Je ontvangt deze e-mail omdat je een Bingr-account hebt zonder plan. Dit is een dienstmelding over je account, daarom krijg je hem ook als je geen nieuws per e-mail ontvangt.",
      testNote: "Testmail uit het beheer.",
    } : {
      subject: "Laatste kans: je Bingr-account wordt over 8 uur verwijderd",
      preheader: "Je account heeft nog steeds geen plan. Kies nu een plan en je account blijft bestaan.",
      eyebrow: "Laatste kans",
      title: "Je account wordt over 8 uur verwijderd",
      paras: [
        "Je Bingr-account heeft nog steeds geen plan. Over 8 uur verwijderen we het, samen met alles wat erin staat.",
        "Kies nu een plan en je account blijft bestaan. Met een abonnement krijg je 3 dagen gratis proberen.",
      ],
      cta: "Mijn account behouden",
      after: [],
      sign: "Het Bingr-team",
      reason: "Je ontvangt deze e-mail omdat je een Bingr-account hebt zonder plan. Dit is een dienstmelding over je account, daarom krijg je hem ook als je geen nieuws per e-mail ontvangt.",
      testNote: "Testmail uit het beheer.",
    };
  }
  return one ? {
    subject: "Your Bingr account is ready, pick a plan to start",
    preheader: "Your account doesn't have a plan yet, so Bingr is locked for now. Start a subscription and get a 3-day free trial.",
    eyebrow: "Your account",
    title: "Your Bingr account is ready",
    paras: [
      `${i.yesterday === false ? "You created a Bingr account earlier" : "You created a Bingr account yesterday"}, but it doesn't have a plan yet, so Bingr is locked for now.`,
      "Start a subscription and you get a 3-day free trial. Cancel any time before it ends and you won't pay anything.",
    ],
    cta: "Choose a plan",
    after: [
      "No plan by tomorrow? Then we'll delete your account and everything in it, so you don't have to do anything to remove it.",
      "Questions? Just reply to this email.",
    ],
    sign: "The Bingr team",
    reason: "You're receiving this email because you have a Bingr account without a plan. This is a service message about your account, so you get it even if you don't receive news by email.",
    testNote: "Test email from the admin.",
  } : {
    subject: "Last chance: your Bingr account will be deleted in 8 hours",
    preheader: "Your account still has no plan. Pick a plan now and your account stays.",
    eyebrow: "Last chance",
    title: "Your account will be deleted in 8 hours",
    paras: [
      "Your Bingr account still has no plan. In 8 hours we'll delete it, together with everything in it.",
      "Pick a plan now and your account stays. You get a 3-day free trial with a subscription.",
    ],
    cta: "Keep my account",
    after: [],
    sign: "The Bingr team",
    reason: "You're receiving this email because you have a Bingr account without a plan. This is a service message about your account, so you get it even if you don't receive news by email.",
    testNote: "Test email from the admin.",
  };
}

const gap = `<div style="height:14px"></div>`;
const signHtml = (t: string) => `<p style="margin:22px 0 0;font-size:15px;line-height:23px;color:#d6d6d6">${esc(t)}</p>`;

export function renderNoPlanMail(i: MailInput): { subject: string; html: string; text: string; url: string } {
  const c = copy(i), url = planUrl(i.lang);
  const subject = i.test ? `[Test] ${c.subject}` : c.subject;
  const content = [
    eyebrow(c.eyebrow), redBar("12px 0 18px"), title(c.title, "0 0 14px"),
    greeting(i.lang, i.firstName),
    c.paras.map((p) => para(p)).join(gap),
    button(url, c.cta), copyLink(i.lang, url),
    ...c.after.map((p) => `<p style="margin:22px 0 0;font-size:15px;line-height:23px;color:#d6d6d6">${esc(p)}</p>`),
    signHtml(c.sign),
    i.test ? `<p style="margin:18px 0 0;font-size:12px;line-height:18px;color:#8c8c8c">${esc(c.testNote)}</p>` : "",
  ].join("\n");
  const html = layout({
    lang: i.lang, docTitle: subject, preheader: c.preheader, label: "Account", contentHtml: content,
    footerHtml: footerHtml({ lang: i.lang, reasonHtml: esc(c.reason), year: i.year }),
  });
  const g = greetingText(i.lang, i.firstName);
  const text = [
    c.title, "", ...(g ? [g, ""] : []), ...c.paras.flatMap((p) => [p, ""]), `${c.cta}: ${url}`, "",
    ...c.after.flatMap((p) => [p, ""]), c.sign, ...(i.test ? ["", c.testNote] : []), "",
    footerText({ lang: i.lang, reason: c.reason, year: i.year }),
  ].join("\n");
  return { subject, html, text, url };
}

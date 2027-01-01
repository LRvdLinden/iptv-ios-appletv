// Build 235 (AVG, recht op dataportabiliteit): export van alle gegevens van één account als JSON (actie export_account in
// device-auth). Pure opbouw en opschonen; het ophalen uit de database staat in device-auth (expliciete kolomlijsten, nooit select *).
//
// Wat erin zit: account (e-mail, aangemaakt), profielen, bronnen, gegevens per onderdeel (sections: lijsten, voortgang,
// instellingen), apparaten, abonnement, aankopen en betalingen, supporttickets met berichten, e-mailvoorkeuren.
// Wat er NIET in zit, ook niet als de gebruiker erom vraagt: wachtwoorden en geheimen in klare tekst (bron-`secrets`,
// tokens van Trakt/OpenSubtitles, pincodes en hun hash), toegangstokens van supporttickets, IP-hashes en interne beheernotities.
// Zo is een verloren of doorgestuurd exportbestand nooit genoeg om in te loggen of een dienst van de gebruiker over te nemen.

export const REDACTED = "[verborgen]";
/** Sleutelnamen waarvan de waarde nooit mee gaat (hoofdletterongevoelig, ook als deel van een naam). */
const SECRET_KEY = /pass(word|wd)?|pwd|secret|token|api[_-]?key|apikey|credential|authorization|cookie|signature|^pin(hash)?$|private[_-]?key/i;
/** Query-parameters in URL's (bv. Xtream get.php?username=…&password=…) waarvan de waarde wegvalt. */
const SECRET_QUERY = /pass(word|wd)?|pwd|secret|token|api[_-]?key|apikey|auth|key/i;

/** Een tekst die een URL is met wachtwoord in de gebruikersinfo of in de query: die delen wegvallen ("verborgen"). Andere tekst blijft. */
export function redactUrl(value: string): string {
  if (!/^[a-z][a-z0-9+.-]*:\/\//i.test(value)) return value;
  try {
    const u = new URL(value);
    let changed = false;
    if (u.password) { u.password = "verborgen"; changed = true; }
    for (const k of [...u.searchParams.keys()]) {
      if (SECRET_QUERY.test(k) && u.searchParams.get(k) !== "verborgen") { u.searchParams.set(k, "verborgen"); changed = true; }
    }
    return changed ? u.toString() : value;
  } catch { return value; }
}

/** Diep opschonen: waarden onder geheime sleutels worden [verborgen], URL's verliezen wachtwoord en geheime query-parameters. */
export function redactSecrets(value: unknown, depth = 0): unknown {
  if (depth > 12) return REDACTED;
  if (typeof value === "string") return redactUrl(value);
  if (Array.isArray(value)) return value.map((v) => redactSecrets(v, depth + 1));
  if (value && typeof value === "object") {
    const out: Record<string, unknown> = {};
    for (const [k, v] of Object.entries(value as Record<string, unknown>)) {
      if (k === "secrets" && v && typeof v === "object" && !Array.isArray(v)) {
        // de namen van de geheime velden blijven zichtbaar (welke er zijn), de waarden nooit
        out[k] = Object.fromEntries(Object.keys(v as object).map((n) => [n, REDACTED]));
      } else if (SECRET_KEY.test(k) && v != null && v !== "" && typeof v !== "boolean") out[k] = REDACTED;
      else out[k] = redactSecrets(v, depth + 1);
    }
    return out;
  }
  return value;
}

export type ExportInput = {
  user: { id: string; email?: string | null; created_at?: string | null };
  profiles: unknown;
  sources: unknown;
  sections: Record<string, unknown>;
  devices: unknown[];
  plan: unknown;
  purchases: unknown[];
  subscriptions: unknown[];
  payments: unknown[];
  tickets: unknown[];
  prefs: unknown;
  at: string;
};

export function buildExport(i: ExportInput) {
  return {
    format: "bingr-account-export",
    version: 1,
    exported_at: i.at,
    note: "Wachtwoorden, tokens en pincodes staan bewust niet in dit bestand. / Passwords, tokens and PINs are deliberately not included.",
    account: { id: i.user.id, email: i.user.email ?? null, created_at: i.user.created_at ?? null },
    profiles: redactSecrets(i.profiles),
    sources: redactSecrets(i.sources),
    sections: redactSecrets(i.sections),
    devices: i.devices,
    plan: i.plan,
    purchases: { purchases: i.purchases, subscriptions: i.subscriptions, payments: i.payments },
    support_tickets: i.tickets,
    email_preferences: i.prefs,
  };
}

// deno test supabase/functions/_shared/trakt_access_test.ts
// Wanneer is `features.trakt` (en dus de Trakt-sleutels in device-auth `config`) voor een Lifetime-rij uit? Alleen bij een
// verlopen tijdelijke sandbox-Lifetime (gekocht, premium_until voorbij) of een abonnementsspiegel zonder lopend einde.
// Elke andere Lifetime (legacy, admin, cadeau, null-bron, gekocht zonder einde) houdt Trakt, ook met een premium_until
// in het verleden (de trigger bingr_account_plans_sandbox wist die bij schrijven toch al) of sandbox = true.
import { DEFAULT_UPGRADE_LINK, entitlements } from "./plans.ts";
import { effectivePlanRow } from "./premium.ts";

const NOW = Date.parse("2026-11-30T12:00:00Z");
const PAST = "2026-11-20T00:00:00Z", FUTURE = "2026-12-20T00:00:00Z";
type R = { plan: string; source: string | null; premium_until: string | null; sandbox?: boolean };
const trakt = (row: R | null) => entitlements(effectivePlanRow(row as never, NOW) as never, DEFAULT_UPGRADE_LINK, "tvos").features.trakt;

Deno.test("Lifetime zonder einde houdt Trakt, welke bron ook", () => {
  for (const source of ["legacy", "admin", "purchase", null]) {
    for (const sandbox of [false, true]) {
      if (!trakt({ plan: "lifetime", source, premium_until: null, sandbox })) throw new Error(`Trakt uit voor ${source}/${sandbox}`);
    }
  }
});

Deno.test("legacy, admin en null-bron: een premium_until (ook in het verleden) heeft geen invloed", () => {
  for (const source of ["legacy", "admin", null]) {
    for (const until of [PAST, FUTURE]) {
      if (!trakt({ plan: "lifetime", source, premium_until: until, sandbox: true })) throw new Error(`Trakt uit voor ${source}/${until}`);
    }
  }
});

Deno.test("gekocht met einde: Trakt tot het einde (tijdelijke sandbox-Lifetime), daarna uit", () => {
  if (!trakt({ plan: "lifetime", source: "purchase", premium_until: FUTURE, sandbox: true })) throw new Error("lopend");
  if (trakt({ plan: "lifetime", source: "purchase", premium_until: PAST, sandbox: true })) throw new Error("verlopen sandbox-Lifetime hoort Gratis te zijn");
});

Deno.test("abonnementsspiegel: alleen met een lopend einde", () => {
  if (!trakt({ plan: "lifetime", source: "subscription", premium_until: FUTURE })) throw new Error("lopend");
  if (trakt({ plan: "lifetime", source: "subscription", premium_until: PAST })) throw new Error("verlopen");
  if (trakt({ plan: "lifetime", source: "subscription", premium_until: null })) throw new Error("zonder einde");
});

Deno.test("geen rij of Gratis: geen Trakt", () => {
  if (trakt(null)) throw new Error("geen rij");
  if (trakt({ plan: "free", source: null, premium_until: null })) throw new Error("free");
});

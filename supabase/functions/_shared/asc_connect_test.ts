// deno test --no-check supabase/functions/_shared/asc_connect_test.ts
// Alleen verzonnen gegevens.
import { buildsView, fail, feedbackView, productsView, reviewsView, snapshot, versionsView } from "./asc_connect.ts";

const eq = (a: unknown, b: unknown, m = "") => { if (JSON.stringify(a) !== JSON.stringify(b)) throw new Error(`${m}: ${JSON.stringify(a)} != ${JSON.stringify(b)}`); };

Deno.test("versies: nieuwste per platform met reviewstatus", () => {
  const v = [
    { attributes: { platform: "IOS", versionString: "1.1.5", appStoreState: "READY_FOR_SALE", createdDate: "2026-11-20T10:00:00Z" } },
    { attributes: { platform: "IOS", versionString: "1.1.6", appStoreState: "PREPARE_FOR_SUBMISSION", createdDate: "2026-12-01T10:00:00Z" } },
    { attributes: { platform: "MAC_OS", versionString: "1.1.5", appStoreState: "IN_REVIEW", createdDate: "2026-11-25T10:00:00Z" } },
  ];
  const s = [{ attributes: { platform: "MAC_OS", state: "IN_REVIEW", submittedDate: "2026-11-26T10:00:00Z" } }];
  const r = versionsView(v, s);
  eq(r.map((x) => [x.platform, x.version, x.state, x.review_state]), [["IOS", "1.1.6", "PREPARE_FOR_SUBMISSION", null], ["MAC_OS", "1.1.5", "IN_REVIEW", "IN_REVIEW"]]);
});
Deno.test("builds: platform en versie uit included", () => {
  const j = { data: [{ attributes: { version: "212", uploadedDate: "2026-12-02T01:00:00Z", processingState: "VALID", expired: false }, relationships: { preReleaseVersion: { data: { id: "p1" } } } }],
    included: [{ type: "preReleaseVersions", id: "p1", attributes: { version: "1.1.6", platform: "TV_OS" } }] };
  eq(buildsView(j), [{ build: "212", platform: "TV_OS", version: "1.1.6", uploaded: "2026-12-02T01:00:00Z", state: "VALID", expired: false }]);
});
Deno.test("reviews: gemiddelde, verdeling, geen namen", () => {
  const rows = [{ id: "a", attributes: { rating: 5, title: "Top", body: "Mooi", territory: "NLD", createdDate: "2026-12-01", reviewerNickname: "geheim" } },
    { id: "b", attributes: { rating: 3, title: "Ok", body: "Prima", territory: "BEL", createdDate: "2026-11-30" } }];
  const r = reviewsView(rows, 2);
  eq(r.average, 4); eq(r.distribution["5"], 1); eq(r.total, 2);
  if (JSON.stringify(r).includes("geheim")) throw new Error("naam gelekt");
  eq(reviewsView([], null).average, null);
});
Deno.test("feedback en producten", () => {
  eq(feedbackView([{ id: "x", attributes: { createdDate: "d", deviceModel: "AppleTV", osVersion: "26", email: "a@b.c" } }])[0].device, "AppleTV");
  if (JSON.stringify(feedbackView([{ id: "x", attributes: { email: "a@b.c" } }])).includes("a@b.c")) throw new Error("e-mail gelekt");
  const p = productsView([{ attributes: { productId: "m", state: "APPROVED", subscriptionPeriod: "ONE_MONTH" } }], [{ attributes: { productId: "l", inAppPurchaseType: "NON_CONSUMABLE", state: "APPROVED" } }]);
  eq([p.subscriptions[0].product_id, p.purchases[0].type], ["m", "NON_CONSUMABLE"]);
});
Deno.test("snapshot: een mislukte sectie laat de rest staan; 403 = asc_forbidden", async () => {
  const get = (path: string) => Promise.resolve(
    path.includes("customerReviews") ? { status: 403, json: null }
    : path.includes("/v1/builds") ? { status: 200, json: { data: [], meta: { paging: { total: 7 } } } }
    : path === "/v1/apps/1" ? { status: 200, json: { data: { attributes: { name: "Bingr", subscriptionStatusUrl: "x" } } } }
    : { status: 200, json: { data: [], meta: { paging: { total: 0 } } } });
  const r = await snapshot(get, "1");
  eq(r.reviews, { ok: false, error: "asc_forbidden" });
  eq(r.builds.total, 7); eq(r.app.name, "Bingr"); eq(r.app.status_url_set, true);
  eq(fail(0).error, "asc_unreachable");
});

// deno test supabase/functions/_shared/connections_store_test.ts
// De compare-and-swap van put_state(connections) met een kleine nep-database (een rij, versleuteld = JSON-tekst) en een
// gelijktijdige schrijver die tussen lezen en schrijven in komt.
import { putConnections } from "./connections_store.ts";

function eq(a: unknown, b: unknown, msg = "") {
  const x = JSON.stringify(a), y = JSON.stringify(b);
  if (x !== y) throw new Error(`${msg} verwacht ${y}, kreeg ${x}`);
}
type Row = { user_id: string; section: string; data: string; updated_at: string };
const tok = (r: string, exp: string) => ({ accessToken: "a-" + r, refreshToken: r, expiresAt: exp, username: "u" });
const OLD = "2027-02-20T10:00:00Z", MID = "2027-02-25T10:00:00Z", NEW = "2027-02-28T10:00:00Z";

/** Nep-supabase voor één tabel; `beforeWrite` draait vóór elke schrijfactie (een tweede apparaat). */
function fake(initial: Row | null, beforeWrite: (rows: Row[], n: number) => void = () => {}) {
  const rows: Row[] = initial ? [initial] : [];
  let writes = 0;
  const q = () => {
    const f: ((r: Row) => boolean)[] = [];
    let op = "select", patch: Partial<Row> = {}, put: Row | null = null, ignore = false;
    const b: any = {
      select: () => b,
      eq: (k: keyof Row, v: unknown) => { f.push((r) => r[k] === v); return b; },
      maybeSingle: () => Promise.resolve({ data: rows.find((r) => f.every((x) => x(r))) ?? null, error: null }),
      update: (p: Partial<Row>) => { op = "update"; patch = p; return b; },
      upsert: (o: Row, opts?: { ignoreDuplicates?: boolean }) => { op = "upsert"; put = o; ignore = !!opts?.ignoreDuplicates; return b; },
      then: (res: (v: unknown) => unknown) => {
        if (op === "select") return Promise.resolve({ data: rows.filter((r) => f.every((x) => x(r))), error: null }).then(res);
        beforeWrite(rows, ++writes);
        if (op === "update") {
          const hit = rows.filter((r) => f.every((x) => x(r)));
          hit.forEach((r) => Object.assign(r, patch));
          return Promise.resolve({ data: hit.map((r) => ({ section: r.section })), error: null }).then(res);
        }
        const cur = rows.find((r) => r.user_id === put!.user_id && r.section === put!.section);
        if (cur) { if (!ignore) Object.assign(cur, put); return Promise.resolve({ data: ignore ? [] : [{ section: cur.section }], error: null }).then(res); }
        rows.push({ ...put! });
        return Promise.resolve({ data: [{ section: put!.section }], error: null }).then(res);
      },
    };
    return b;
  };
  return { rows, db: { from: () => q() } };
}
const io = (counts: string[] = []) => ({
  seal: (v: unknown) => Promise.resolve(JSON.stringify(v)),
  open: (s: string) => Promise.resolve(JSON.parse(s)),
  count: (k: string) => { counts.push(k); return Promise.resolve(); },
});
const row = (doc: unknown, at = "2026-11-29T20:00:00.123456+00:00"): Row => ({ user_id: "u1", section: "connections", data: JSON.stringify(doc), updated_at: at });
const stored = (rows: Row[]) => JSON.parse(rows[0].data);

Deno.test("eerste keer: de rij wordt aangemaakt en geteld", async () => {
  const { rows, db } = fake(null);
  const counts: string[] = [];
  const r = await putConnections(db, "u1", { trakt: tok("r1", NEW), updatedAt: "2026-11-29T20:00:00Z" }, io(counts));
  eq(r.kept, null);
  eq(stored(rows).trakt.refreshToken, "r1");
  eq(counts, ["conn_put", "conn_linked"]);
});

Deno.test("verouderd apparaat: het nieuwere token blijft en de app krijgt het terug", async () => {
  const { rows, db } = fake(row({ trakt: tok("r2", NEW), updatedAt: "2026-11-29T20:00:00Z" }));
  const counts: string[] = [];
  const r = await putConnections(db, "u1", { trakt: tok("r1", OLD), updatedAt: "2026-11-29T23:00:00Z" }, io(counts));
  eq(r.kept, "trakt_token");
  eq((r.data as any).trakt.refreshToken, "r2");
  eq(stored(rows).trakt.refreshToken, "r2");
  eq(counts, ["conn_put", "conn_kept_token"]);
});

Deno.test("gelijktijdige schrijver: opnieuw lezen en het token van de ander niet overschrijven", async () => {
  // tussen lezen en schrijven ververst een ander apparaat naar r3 (nieuwer dan ons r2)
  const { rows, db } = fake(row({ trakt: tok("r1", OLD), updatedAt: "2026-11-29T20:00:00Z" }), (rs, n) => {
    if (n === 1) { rs[0].data = JSON.stringify({ trakt: tok("r3", NEW), updatedAt: "2026-11-29T20:00:01Z" }); rs[0].updated_at = "2026-11-29T20:00:01.5+00:00"; }
  });
  const counts: string[] = [];
  const r = await putConnections(db, "u1", { trakt: tok("r2", MID), updatedAt: "2026-11-29T20:00:02Z" }, io(counts));
  eq(r.kept, "trakt_token");
  eq(stored(rows).trakt.refreshToken, "r3", "het nieuwste token wint de race");
});

Deno.test("gelijktijdige schrijver bij een nieuwe rij: geen dubbele rij, wel samengevoegd", async () => {
  const { rows, db } = fake(null, (rs, n) => { if (n === 1) rs.push(row({ trakt: tok("r3", NEW), updatedAt: "2026-11-29T20:00:01Z" })); });
  const r = await putConnections(db, "u1", { trakt: tok("r1", OLD), updatedAt: "2026-11-29T20:00:02Z" }, io());
  eq(rows.length, 1);
  eq(r.kept, "trakt_token");
  eq(stored(rows).trakt.refreshToken, "r3");
});

Deno.test("blijft het vergelijken falen (formaatverschil in updated_at), dan schrijft de laatste ronde toch, mét samenvoeging", async () => {
  const { rows, db } = fake(row({ trakt: tok("r2", NEW), updatedAt: "2026-11-29T20:00:00Z" }), (rs) => { rs[0].updated_at = String(Math.random()); });
  const counts: string[] = [];
  const r = await putConnections(db, "u1", { trakt: tok("r1", OLD), opensubtitles: { token: "t", username: "k" }, updatedAt: "2026-11-29T23:00:00Z" }, io(counts));
  eq(r.kept, "trakt_token");
  eq(stored(rows).trakt.refreshToken, "r2");
  eq(stored(rows).opensubtitles.username, "k");
  eq(counts.includes("conn_conflict"), true);
});

Deno.test("een onleesbare opgeslagen rij blokkeert het opslaan niet", async () => {
  const { rows, db } = fake({ user_id: "u1", section: "connections", data: "geen json", updated_at: "x" });
  const r = await putConnections(db, "u1", { trakt: tok("r1", NEW), updatedAt: "2026-11-29T20:00:00Z" }, io());
  eq(r.kept, null);
  eq(stored(rows).trakt.refreshToken, "r1");
});

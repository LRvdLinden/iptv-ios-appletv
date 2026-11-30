// put_state voor de section `connections` (Trakt- en OpenSubtitles-koppeling) met bescherming tegen verouderde Trakt-tokens
// (_shared/trakt_state.ts). Lezen, samenvoegen en schrijven gaan als compare-and-swap op `updated_at`; schrijft een ander
// apparaat tussendoor, dan opnieuw lezen en samenvoegen (max. 4 rondes; de laatste schrijft altijd, de samenvoeging met het
// zojuist gelezen token blijft). Getest in connections_store_test.ts met een nep-database.
import { mergeConnections, traktChange, type Kept } from "./trakt_state.ts";

// deno-lint-ignore no-explicit-any
type Db = any;
export type ConnectionsIo = {
  seal: (v: unknown) => Promise<string>;
  open: (s: string) => Promise<unknown>;
  /** diagnose-teller (soort, aantal); mag nooit gooien of blokkeren */
  count: (kind: string) => Promise<void>;
};
export type PutConnections = { updatedAt: string; kept: Kept; data: unknown };

export const KEPT_KIND: Record<Exclude<Kept, null>, string> = { trakt_token: "conn_kept_token", trakt_clear: "conn_kept_clear", trakt_missing: "conn_kept_missing" };

export async function putConnections(db: Db, userId: string, incoming: unknown, io: ConnectionsIo, now: () => string = () => new Date().toISOString()): Promise<PutConnections> {
  for (let attempt = 0; attempt < 4; attempt++) {
    const { data: cur, error: ce } = await db.from("account_state").select("data,updated_at").eq("user_id", userId).eq("section", "connections").maybeSingle();
    if (ce) throw new Error(ce.message ?? "account_state");
    let stored: unknown = null;
    if (cur?.data) { try { stored = await io.open(cur.data); } catch { stored = null; } }
    const m = mergeConnections(stored, incoming);
    const updated_at = now();
    const sealed = await io.seal(m.data);
    const last = attempt === 3;
    if (cur && !last) {
      const { data: upd, error } = await db.from("account_state").update({ data: sealed, updated_at })
        .eq("user_id", userId).eq("section", "connections").eq("updated_at", cur.updated_at).select("section");
      if (error) throw new Error(error.message ?? "account_state");
      if (!upd?.length) continue; // een ander apparaat schreef intussen
    } else if (!cur && !last) {
      const { data: ins, error } = await db.from("account_state").upsert({ user_id: userId, section: "connections", data: sealed, updated_at },
        { onConflict: "user_id,section", ignoreDuplicates: true }).select("section");
      if (error) throw new Error(error.message ?? "account_state");
      if (!ins?.length) continue;
    } else {
      const { error } = await db.from("account_state").upsert({ user_id: userId, section: "connections", data: sealed, updated_at });
      if (error) throw new Error(error.message ?? "account_state");
      await io.count("conn_conflict");
    }
    await io.count("conn_put");
    if (m.kept) await io.count(KEPT_KIND[m.kept]);
    const ch = traktChange(stored, m.data);
    if (ch) await io.count(ch === "linked" ? "conn_linked" : ch === "cleared" ? "conn_cleared" : "conn_replaced");
    return { updatedAt: updated_at, kept: m.kept, data: m.data };
  }
  throw new Error("onbereikbaar");
}

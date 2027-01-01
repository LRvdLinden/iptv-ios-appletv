// Build 235: lezen-wijzigen-schrijven van een sectie met compare-and-swap op `rev` (patch_state). De database-kant is
// bingr_state_put (schema.sql): onder een slot per account en sectie wordt alleen geschreven als `rev` nog gelijk is aan wat
// hier gelezen is; anders komt er een conflict terug en lezen we opnieuw (max. 6 rondes), zodat wijzigingen van andere apparaten
// nooit overschreven worden. Getest in state_store_test.ts met een nep-database.
import { applyPatch, type PatchOp } from "./state_patch.ts";

export type StateRead = { rev: number; data: unknown; updatedAt: string } | null;
export type StateWrite =
  | { ok: true; rev: number; updatedAt: string }
  | { ok: false; conflict: true; rev: number };
export type StateIo = {
  /** null = de sectie bestaat niet (rev 0) */
  read: (section: string) => Promise<StateRead>;
  /** schrijft `doc` als de revisie nog `baseRev` is (0 = alleen aanmaken) */
  write: (section: string, doc: unknown, baseRev: number) => Promise<StateWrite>;
};
export type PatchResult =
  | { ok: true; rev: number; updatedAt: string; changed: boolean; list: unknown[] }
  | { ok: false; error: "bad_list" | "conflict_retry" };

export async function patchState(io: StateIo, section: string, list: string, ops: PatchOp[], now: () => string = () => new Date().toISOString(), tries = 6): Promise<PatchResult> {
  for (let i = 0; i < tries; i++) {
    const cur = await io.read(section);
    const applied = applyPatch(cur?.data ?? null, list, ops, now());
    if (!applied.ok) return { ok: false, error: applied.error };
    const items = Array.isArray(applied.doc[list]) ? applied.doc[list] as unknown[] : [];
    // niets veranderd: niets schrijven (ook geen revisie ophogen)
    if (!applied.changed) return { ok: true, rev: cur?.rev ?? 0, updatedAt: cur?.updatedAt ?? "", changed: false, list: items };
    const w = await io.write(section, applied.doc, cur?.rev ?? 0);
    if (w.ok) return { ok: true, rev: w.rev, updatedAt: w.updatedAt, changed: applied.changed, list: items };
    // conflict: iemand schreef tussendoor, opnieuw lezen en toepassen
  }
  return { ok: false, error: "conflict_retry" };
}

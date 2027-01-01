// Build 235: patch_state (docs/ACCOUNT.md "Build 235: revisies en patch_state"). Pure logica: een lijst op id in een sectie
// (bv. `myList` of `watched` in `profile.<id>`) aanpassen met set/remove, zonder de rest van het document aan te raken.
// De server past dit toe op het zojuist gelezen document en schrijft het met een compare-and-swap op `rev` terug
// (state_store.ts), dus gelijktijdige wijzigingen van andere apparaten gaan niet verloren.
//
// Conventie van de apps (zie docs/SYNC221.md): een lijst is `[{id, at, ...}]` (oudere apps ook kale strings), en verwijderen laat
// een grafsteen achter in `removed.<lijst>[id] = ISO-tijd`, zodat een apparaat met een oude kopie het item niet terugzet.

export const PATCH_MAX_OPS = 200;
export const TOMBSTONE_MS = 90 * 864e5;
/** Namen die nooit als lijst gepatcht worden (pincode, grafstenen, tijdstempel). */
export const FORBIDDEN_LISTS = new Set(["pin", "pinHash", "removed", "updatedAt"]);
const LIST_NAME = /^[A-Za-z][A-Za-z0-9_]{0,39}$/;

export type PatchOp = { op: "set" | "remove"; id: string; value?: Record<string, unknown> };
export type ParsedPatch = { ok: true; list: string; ops: PatchOp[] } | { ok: false; error: "bad_list" | "bad_ops" };

const isObj = (v: unknown): v is Record<string, unknown> => !!v && typeof v === "object" && !Array.isArray(v);

/** Invoer controleren. `list` is optioneel en standaard "myList". */
export function parsePatch(body: { list?: unknown; ops?: unknown }): ParsedPatch {
  const list = body.list == null ? "myList" : String(body.list);
  if (!LIST_NAME.test(list) || FORBIDDEN_LISTS.has(list)) return { ok: false, error: "bad_list" };
  if (!Array.isArray(body.ops) || body.ops.length === 0 || body.ops.length > PATCH_MAX_OPS) return { ok: false, error: "bad_ops" };
  const ops: PatchOp[] = [];
  for (const o of body.ops) {
    if (!isObj(o) || (o.op !== "set" && o.op !== "remove")) return { ok: false, error: "bad_ops" };
    if (typeof o.id !== "string" || !o.id || o.id.length > 200) return { ok: false, error: "bad_ops" };
    if (o.value !== undefined && o.value !== null && !isObj(o.value)) return { ok: false, error: "bad_ops" };
    if (o.op === "remove" && o.value !== undefined && o.value !== null) return { ok: false, error: "bad_ops" };
    ops.push(o.op === "set" ? { op: "set", id: o.id, ...(isObj(o.value) ? { value: o.value } : {}) } : { op: "remove", id: o.id });
  }
  return { ok: true, list, ops };
}

const keyOf = (e: unknown): string | null => typeof e === "string" ? e : isObj(e) && typeof e.id === "string" ? e.id : null;

export type Applied = { ok: true; doc: Record<string, unknown>; changed: boolean } | { ok: false; error: "bad_list" };

/**
 * Past de ops in volgorde toe op `doc` (null = leeg document).
 *  - set:    het element met dit id (exact) wordt vervangen door `{...value, id}` (zonder value: `{id, at: nu}`; bestaat het element al
 *            en is er geen value, dan blijft het ongemoeid = idempotent). Een grafsteen voor dit id vervalt. Dubbele elementen met dit id verdwijnen.
 *  - remove: alle elementen met dit id (exact) verdwijnen en `removed.<lijst>[id]` wordt nu (alleen als het er stond of al een grafsteen was,
 *            zodat een onbekend id geen grafsteen maakt). Een onbekend id is geen fout.
 * `updatedAt` van het document wordt alleen gezet als er iets veranderde. Onbekende sleutels blijven staan.
 */
export function applyPatch(doc: unknown, list: string, ops: PatchOp[], now: string): Applied {
  const base: Record<string, unknown> = isObj(doc) ? doc : {};
  const cur = base[list];
  if (cur !== undefined && cur !== null && !Array.isArray(cur)) return { ok: false, error: "bad_list" };
  let items: unknown[] = Array.isArray(cur) ? [...cur] : [];
  const removedAll = isObj(base.removed) ? base.removed : {};
  const gone: Record<string, unknown> = isObj(removedAll[list]) ? { ...(removedAll[list] as Record<string, unknown>) } : {};
  let changed = false;
  for (const o of ops) {
    const idx = items.map((e, i) => keyOf(e) === o.id ? i : -1).filter((i) => i >= 0);
    if (o.op === "set") {
      const next = o.value ? { ...o.value, id: o.id } : { id: o.id, at: now };
      if (idx.length === 1 && !o.value) { /* staat er al, geen value: niets te doen */
        if (o.id in gone) { delete gone[o.id]; changed = true; }
        continue;
      }
      if (idx.length === 1 && JSON.stringify(items[idx[0]]) === JSON.stringify(next) && !(o.id in gone)) continue;
      const first = idx[0];
      items = items.filter((e) => keyOf(e) !== o.id);
      if (first === undefined) items.push(next); else items.splice(Math.min(first, items.length), 0, next);
      delete gone[o.id];
      changed = true;
    } else {
      if (idx.length) { items = items.filter((e) => keyOf(e) !== o.id); gone[o.id] = now; changed = true; }
      else if (o.id in gone) { gone[o.id] = now; changed = true; }
    }
  }
  if (!changed) return { ok: true, doc: base, changed: false };
  const cut = Date.now() - TOMBSTONE_MS;
  for (const [k, v] of Object.entries(gone)) { const t = Date.parse(String(v)); if (Number.isFinite(t) && t < cut) delete gone[k]; }
  return { ok: true, doc: { ...base, [list]: items, removed: { ...removedAll, [list]: gone }, updatedAt: now }, changed: true };
}

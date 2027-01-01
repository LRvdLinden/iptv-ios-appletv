// Unittests van patch_state (build 235): invoer, set/remove op id, grafstenen, idempotentie, en het lezen-wijzigen-schrijven met
// een gelijktijdige schrijver (nep-database met dezelfde compare-and-swap als bingr_state_put).
import { assert, assertEquals } from "jsr:@std/assert@1";
import { applyPatch, parsePatch, PATCH_MAX_OPS, TOMBSTONE_MS } from "./state_patch.ts";
import { patchState, type StateIo, type StateRead } from "./state_store.ts";

const NOW = "2027-01-01T10:00:00.000Z";
type Doc = Record<string, unknown>;

Deno.test("parsePatch: standaardlijst, grenzen en verboden namen", () => {
  assertEquals(parsePatch({ ops: [{ op: "set", id: "a" }] }), { ok: true, list: "myList", ops: [{ op: "set", id: "a" }] });
  assertEquals(parsePatch({ list: "watched", ops: [{ op: "remove", id: "a" }] }).ok, true);
  for (const bad of ["pin", "pinHash", "removed", "updatedAt", "", "1x", "a b", "x".repeat(41), "__proto__"]) {
    assertEquals(parsePatch({ list: bad, ops: [{ op: "set", id: "a" }] }), { ok: false, error: "bad_list" }, bad);
  }
  for (const ops of [undefined, null, [], "x", [null], [{ op: "add", id: "a" }], [{ op: "set" }], [{ op: "set", id: "" }], [{ op: "set", id: 5 }],
    [{ op: "set", id: "x".repeat(201) }], [{ op: "set", id: "a", value: "s" }], [{ op: "set", id: "a", value: [1] }], [{ op: "remove", id: "a", value: { a: 1 } }],
    Array.from({ length: PATCH_MAX_OPS + 1 }, () => ({ op: "set", id: "a" }))]) {
    assertEquals(parsePatch({ ops }), { ok: false, error: "bad_ops" }, JSON.stringify(ops)?.slice(0, 60));
  }
  assertEquals(parsePatch({ ops: Array.from({ length: PATCH_MAX_OPS }, (_, i) => ({ op: "set", id: "i" + i })) }).ok, true);
});

Deno.test("set: nieuw element, vervangen, idempotent, rest van het document blijft", () => {
  const doc = { name: "Ik", myList: [{ id: "s|1", at: "2026-01-01T00:00:00Z" }], other: [1], pinHash: "x" };
  const r = applyPatch(doc, "myList", [{ op: "set", id: "s|2" }], NOW);
  assert(r.ok && r.changed);
  assertEquals(r.doc.myList, [{ id: "s|1", at: "2026-01-01T00:00:00Z" }, { id: "s|2", at: NOW }]);
  assertEquals([r.doc.name, r.doc.other, r.doc.pinHash, r.doc.updatedAt], ["Ik", [1], "x", NOW]);
  // al aanwezig zonder value: niets
  const again = applyPatch(r.doc, "myList", [{ op: "set", id: "s|2" }], "2027-01-02T00:00:00.000Z");
  assert(again.ok && !again.changed);
  assertEquals(again.doc, r.doc);
  // vervangen door value (id blijft, positie blijft)
  const v = applyPatch(r.doc, "myList", [{ op: "set", id: "s|1", value: { at: "2027-01-01T00:00:00Z", x: 1 } }], NOW);
  assert(v.ok && v.changed);
  assertEquals(v.doc.myList, [{ at: "2027-01-01T00:00:00Z", x: 1, id: "s|1" }, { id: "s|2", at: NOW }]);
  // value kan het id niet wijzigen
  const w = applyPatch(null, "myList", [{ op: "set", id: "a", value: { id: "andere" } }], NOW);
  assert(w.ok); assertEquals(w.doc.myList, [{ id: "a" }]);
});

Deno.test("set: kale strings, dubbelen en een grafsteen vervalt", () => {
  const doc = { myList: ["a", { id: "a", at: "x" }, "b"], removed: { myList: { a: "2026-12-31T00:00:00Z", z: "2026-12-30T00:00:00Z" }, watched: { q: "t" } } };
  const r = applyPatch(doc, "myList", [{ op: "set", id: "a", value: { at: NOW } }], NOW);
  assert(r.ok && r.changed);
  assertEquals(r.doc.myList, [{ at: NOW, id: "a" }, "b"]);
  assertEquals(r.doc.removed, { myList: { z: "2026-12-30T00:00:00Z" }, watched: { q: "t" } });
  // staat er al en is er een grafsteen: grafsteen weg, verder niets
  const g = applyPatch({ myList: ["a"], removed: { myList: { a: "t" } } }, "myList", [{ op: "set", id: "a" }], NOW);
  assert(g.ok && g.changed); assertEquals(g.doc.removed, { myList: {} });
});

Deno.test("remove: verwijdert alle exemplaren, grafsteen, onbekend id is geen fout", () => {
  const doc = { myList: ["a", { id: "a" }, { id: "b", at: "t" }], removed: { watched: { w: "t" } } };
  const r = applyPatch(doc, "myList", [{ op: "remove", id: "a" }], NOW);
  assert(r.ok && r.changed);
  assertEquals(r.doc.myList, [{ id: "b", at: "t" }]);
  assertEquals(r.doc.removed, { watched: { w: "t" }, myList: { a: NOW } });
  const none = applyPatch(r.doc, "myList", [{ op: "remove", id: "onbekend" }], "2027-02-01T00:00:00.000Z");
  assert(none.ok && !none.changed);
  assertEquals(none.doc, r.doc);
  assert(!("removed" in (applyPatch({}, "myList", [{ op: "remove", id: "x" }], NOW) as { doc: Doc }).doc));
});

Deno.test("volgorde van ops telt en oude grafstenen worden opgeruimd", () => {
  const r = applyPatch({ myList: [] }, "myList", [{ op: "set", id: "a" }, { op: "remove", id: "a" }, { op: "set", id: "b" }, { op: "set", id: "a" }], NOW);
  assert(r.ok);
  assertEquals((r.doc.myList as { id: string }[]).map((e) => e.id), ["b", "a"]);
  assertEquals(r.doc.removed, { myList: {} });
  const old = new Date(Date.now() - TOMBSTONE_MS - 864e5).toISOString();
  const p = applyPatch({ myList: [{ id: "x" }], removed: { myList: { oud: old, nieuw: NOW } } }, "myList", [{ op: "remove", id: "x" }], NOW);
  assert(p.ok); assertEquals(Object.keys((p.doc.removed as { myList: Doc }).myList).sort(), ["nieuw", "x"]);
});

Deno.test("een lijst die geen array is, wordt niet overschreven", () => {
  assertEquals(applyPatch({ myList: "kapot" }, "myList", [{ op: "set", id: "a" }], NOW), { ok: false, error: "bad_list" });
  assertEquals(applyPatch({ myList: { a: 1 } }, "myList", [{ op: "set", id: "a" }], NOW), { ok: false, error: "bad_list" });
  const n = applyPatch({ myList: null }, "myList", [{ op: "set", id: "a" }], NOW);
  assert(n.ok && n.changed);
});

// nep-database met dezelfde compare-and-swap als bingr_state_put
function fakeDb(initial?: unknown) {
  let row: { rev: number; data: unknown; updatedAt: string } | null = initial === undefined ? null : { rev: 1, data: initial, updatedAt: "t0" };
  let writes = 0, reads = 0;
  const io: StateIo & { before?: () => void } = {
    read: (): Promise<StateRead> => { reads++; const r = row && { rev: row.rev, data: structuredClone(row.data), updatedAt: row.updatedAt }; io.before?.(); return Promise.resolve(r); },
    write: (_s, doc, base) => {
      if ((row?.rev ?? 0) !== base) return Promise.resolve({ ok: false as const, conflict: true as const, rev: row?.rev ?? 0 });
      writes++; row = { rev: (row?.rev ?? 0) + 1, data: structuredClone(doc), updatedAt: "t" + writes }; return Promise.resolve({ ok: true as const, rev: row.rev, updatedAt: row.updatedAt });
    },
  };
  return { io, get row() { return row; }, set(r: typeof row) { row = r; }, get writes() { return writes; }, get reads() { return reads; } };
}

Deno.test("patchState: schrijft met de gelezen revisie en verhoogt rev", async () => {
  const db = fakeDb({ myList: [{ id: "a" }] });
  const r = await patchState(db.io, "profile.x", "myList", [{ op: "set", id: "b" }], () => NOW);
  assert(r.ok); assertEquals([r.rev, r.changed, (r.list as { id: string }[]).map((e) => e.id)], [2, true, ["a", "b"]]);
  assertEquals(db.row?.rev, 2);
});

Deno.test("patchState: niets veranderd = niets geschreven, ook niet voor een ontbrekende sectie", async () => {
  const db = fakeDb({ myList: [{ id: "a" }] });
  const r = await patchState(db.io, "s", "myList", [{ op: "set", id: "a" }, { op: "remove", id: "zzz" }]);
  assert(r.ok && !r.changed && r.rev === 1 && db.writes === 0);
  const empty = fakeDb();
  const e = await patchState(empty.io, "s", "myList", [{ op: "remove", id: "a" }]);
  assert(e.ok && !e.changed && e.rev === 0 && empty.writes === 0 && empty.row === null);
  const created = await patchState(empty.io, "s", "myList", [{ op: "set", id: "a" }], () => NOW);
  assert(created.ok && created.rev === 1 && (empty.row as { rev: number } | null)?.rev === 1);
});

Deno.test("patchState: een gelijktijdige schrijver gaat niet verloren (opnieuw lezen)", async () => {
  const db = fakeDb({ myList: [{ id: "a" }] });
  let fired = 0;
  db.io.before = () => {
    // na de eerste read schrijft een ander apparaat een item
    if (fired++ === 0) queueMicrotask(() => db.set({ rev: 2, data: { myList: [{ id: "a" }, { id: "ander" }] }, updatedAt: "x" }));
  };
  const r = await patchState(db.io, "s", "myList", [{ op: "set", id: "mijn" }], () => NOW);
  assert(r.ok);
  assertEquals((db.row?.data as { myList: { id: string }[] }).myList.map((e) => e.id), ["a", "ander", "mijn"]);
  assertEquals(db.reads, 2);
});

Deno.test("patchState: blijvend conflict geeft conflict_retry, een kapotte lijst bad_list", async () => {
  const db = fakeDb({ myList: [] });
  db.io.write = () => Promise.resolve({ ok: false, conflict: true, rev: 9 });
  assertEquals(await patchState(db.io, "s", "myList", [{ op: "set", id: "a" }], () => NOW, 3), { ok: false, error: "conflict_retry" });
  const bad = fakeDb({ myList: "x" });
  assertEquals(await patchState(bad.io, "s", "myList", [{ op: "set", id: "a" }]), { ok: false, error: "bad_list" });
});

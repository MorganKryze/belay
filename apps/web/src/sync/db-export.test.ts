import { changesFromRows } from "@belay/shared/sync/export/changes";
import type { Change } from "@belay/shared/sync/schema";
import { sessionByCode, starterProgram } from "@belay/shared/training/program";
import { DEFAULT_SCHEDULE, SEED, seedId } from "@belay/shared/training/stored-program";
import { IDBFactory, IDBObjectStore } from "fake-indexeddb";
import { afterEach, beforeEach, describe, expect, it, vi } from "vitest";
import { type AccountDb, openAccountDb, readOutbox, recordChanges } from "./db";
import { importChanges, readExportRows } from "./db-export";

const T = (m: number) => new Date(Date.UTC(2026, 10, 20, 7, m)).toISOString();
const W = "0199c3a2-7b1e-7cc0-8f3e-2d4b5a6c7d90";
const SET1 = "0199c3a2-7b1e-7cc0-8f3e-2d4b5a6c7d91";
const SET2 = "0199c3a2-7b1e-7cc0-8f3e-2d4b5a6c7d92";
const SUP = "0199c3a2-7b1e-7cc0-8f3e-2d4b5a6c7d93";
const NOTE = "0199c3a2-7b1e-7cc0-8f3e-2d4b5a6c7d94";
const ACT = "0199c3a2-7b1e-7cc0-8f3e-2d4b5a6c7d95";
const SUP2 = "0199c3a2-7b1e-7cc0-8f3e-2d4b5a6c7d96";
const P2 = "0199c3a2-7b1e-7cc0-8f3e-2d4b5a6c7d80";
const S2 = "0199c3a2-7b1e-7cc0-8f3e-2d4b5a6c7d81";
const SLOT2 = "0199c3a2-7b1e-7cc0-8f3e-2d4b5a6c7d82";
const A = seedId(1);
const BENCH = seedId(0x101);
const PLAN = [...sessionByCode("A", starterProgram)!.slots];
const bench = SEED.slots.find((s) => s.id === BENCH)!;

// What a person enters in local mode: every kind, edits after creations, tombstones.
const fixture: Change[] = [
  { kind: "weight", date: "2026-11-19", weightKg: 81, at: T(0) },
  { kind: "weight", date: "2026-11-20", weightKg: 80.4, at: T(1) },
  { kind: "weight", date: "2026-11-19", weightKg: null, at: T(2) },
  { kind: "measure", date: "2026-11-20", field: "waist", value: 85, at: T(3) },
  { kind: "measure", date: "2026-11-20", field: "hip", value: 99.5, at: T(4) },
  { kind: "intake", date: "2026-11-20", field: "protein", value: 140, at: T(5) },
  { kind: "profile", field: "height", value: 180, at: T(6) },
  { kind: "profile", field: "formula", value: "male", at: T(7) },
  { kind: "target", minPct: 0.6, maxPct: 0.9, at: T(8) },
  { kind: "supplement", id: SUP, field: "name", value: "Créatine", at: T(9) },
  { kind: "supplementLog", supplementId: SUP, date: "2026-11-20", taken: true, at: T(10) },
  { kind: "supplement", id: SUP, field: "removed", value: true, at: T(11) },
  {
    kind: "annotation",
    id: NOTE,
    field: "fields",
    date: "2026-11-20",
    type: "deload",
    label: "semaine légère",
    at: T(12),
  },
  { kind: "annotation", id: NOTE, field: "removed", value: true, at: T(13) },
  { kind: "steps", date: "2026-11-20", value: 9400, at: T(14) },
  {
    kind: "activity",
    id: ACT,
    field: "fields",
    date: "2026-11-20",
    type: "climbing",
    durationMin: 90,
    cardioType: null,
    climbStyle: "boulder",
    climbRuns: 14,
    climbGrade: "6b+",
    climbColor: null,
    at: T(15),
  },
  { kind: "programSession", id: A, field: "name", value: "Poussée", at: T(16) },
  { kind: "programSlot", id: BENCH, field: "sets", value: 4, at: T(17) },
  { kind: "programSlot", id: BENCH, field: "rest", value: 150, at: T(18) },
  {
    kind: "program",
    id: P2,
    field: "create",
    name: "Hiver",
    schedule: DEFAULT_SCHEDULE,
    at: T(19),
  },
  {
    kind: "programSession",
    id: S2,
    field: "create",
    name: "Jambes",
    programId: P2,
    position: 0,
    at: T(20),
  },
  {
    kind: "programSlot",
    id: SLOT2,
    field: "create",
    sessionId: S2,
    position: 0,
    rule: null,
    exerciseId: bench.exerciseId,
    sets: 3,
    repRange: [8, 10],
    rirTarget: [1, 2],
    restSec: 120,
    warmupSets: 1,
    isMain: true,
    groupKey: null,
    at: T(21),
  },
  { kind: "programSlot", id: SLOT2, field: "reps", value: [6, 8], measure: null, at: T(22) },
  { kind: "program", id: P2, field: "name", value: "Hiver 2", at: T(23) },
  { kind: "activeProgram", programId: P2, at: T(24) },
  {
    kind: "workout",
    id: W,
    field: "start",
    sessionCode: "A",
    sessionId: A,
    plan: PLAN,
    startedAt: T(30),
    at: T(30),
  },
  {
    kind: "set",
    id: SET1,
    workoutId: W,
    field: "create",
    slotIndex: 0,
    position: 3,
    exerciseId: PLAN[0]!.exerciseId,
    warmup: false,
    weightKg: 60,
    reps: 8,
    seconds: null,
    rir: 2,
    doneAt: T(35),
    at: T(35),
  },
  {
    kind: "set",
    id: SET1,
    workoutId: W,
    field: "values",
    weightKg: 62.5,
    reps: 7,
    seconds: null,
    rir: 1,
    at: T(36),
  },
  {
    kind: "set",
    id: SET2,
    workoutId: W,
    field: "create",
    slotIndex: 0,
    position: 4,
    exerciseId: PLAN[0]!.exerciseId,
    warmup: false,
    weightKg: 60,
    reps: 6,
    seconds: null,
    rir: 2,
    doneAt: T(38),
    at: T(38),
  },
  { kind: "set", id: SET2, workoutId: W, field: "removed", value: true, at: T(39) },
  { kind: "workout", id: W, field: "note", value: "bonne séance", at: T(40) },
  { kind: "workout", id: W, field: "startedAt", value: T(29), at: T(41) },
  { kind: "workout", id: W, field: "ended", value: T(45), at: T(45) },
];

const NOW = new Date(Date.UTC(2026, 10, 26, 9, 0)).toISOString();
// A creatine supplement renamed to a name without the word: it stays creatine.
const renamed: Change[] = [
  { kind: "supplement", id: SUP2, field: "name", value: "Créatine", at: T(25) },
  { kind: "supplement", id: SUP2, field: "name", value: "Magnésium", at: T(26) },
];

let from: AccountDb;
let into: AccountDb;
beforeEach(async () => {
  indexedDB = new IDBFactory();
  from = await openAccountDb("device-a");
  into = await openAccountDb("device-b");
  // One write per change, as the screens record them.
  for (const change of [...fixture, ...renamed]) await recordChanges(from, [change]);
});
afterEach(() => vi.restoreAllMocks());

const fileOf = async (db: AccountDb) => changesFromRows(await readExportRows(db), NOW);

describe("importing the changes a file rebuilds", () => {
  it("gives the other store the same rows, every kind, tombstone and renamed supplement", async () => {
    await importChanges(into, await fileOf(from));
    const rows = await readExportRows(into);
    expect(rows).toEqual(await readExportRows(from));
    expect(rows.supplements.find((s) => s.id === SUP2)).toMatchObject({
      name: "Magnésium",
      kind: "creatine",
    });
  });

  it("queues what it writes, so it syncs like any edit", async () => {
    const { written } = await importChanges(into, await fileOf(from));
    expect(written).toBeGreaterThan(0);
    expect(await readOutbox(into)).toHaveLength(written);
  });

  it("an effort-only session counts no entry, and its effort counts once", async () => {
    await importChanges(into, await fileOf(from));
    const effort: Change = { kind: "workout", id: W, field: "effort", value: 4, at: T(70) };
    const counts = await importChanges(into, [effort]);
    expect(counts).toEqual({ written: 1, refused: 0, entries: 0, efforts: 1 });
    expect(await importChanges(into, [effort])).toEqual({
      written: 0,
      refused: 0,
      entries: 0,
      efforts: 0,
    });
  });

  it("a file with entries counts them as before, beside an effort", async () => {
    await importChanges(into, await fileOf(from));
    const counts = await importChanges(into, [
      { kind: "workout", id: W, field: "effort", value: 4, at: T(70) },
      { kind: "weight", date: "2026-11-22", weightKg: 80, at: T(71) },
    ]);
    expect(counts).toEqual({ written: 2, refused: 0, entries: 1, efforts: 1 });
  });

  it("twice changes nothing", async () => {
    const changes = await fileOf(from);
    await importChanges(into, changes);
    const [rows, queued] = [await readExportRows(into), (await readOutbox(into)).length];
    expect(await importChanges(into, changes)).toEqual({
      written: 0,
      refused: 0,
      entries: 0,
      efforts: 0,
    });
    expect(await readExportRows(into)).toEqual(rows);
    expect(await readOutbox(into)).toHaveLength(queued);
  });

  it("an older file never replaces a later value", async () => {
    await recordChanges(into, [
      { kind: "weight", date: "2026-11-20", weightKg: 79.9, at: T(50) },
      { ...(fixture.find((c) => c.kind === "set" && c.field === "create") as Change), at: T(33) },
      {
        kind: "set",
        id: SET1,
        workoutId: W,
        field: "values",
        weightKg: 70,
        reps: 5,
        seconds: null,
        rir: 0,
        at: T(50),
      },
    ]);
    await importChanges(into, await fileOf(from));
    const rows = await readExportRows(into);
    expect(rows.weights.find((w) => w.date === "2026-11-20")?.weightKg).toBe(79.9);
    expect(rows.sets.find((s) => s.id === SET1)).toMatchObject({ weightKg: 70, reps: 5 });
  });

  it("a file timed ahead of the clock never outruns a later edit", async () => {
    const after = (min: number) => new Date(Date.parse(NOW) + min * 60_000).toISOString();
    const rows = {
      ...(await readExportRows(from)),
      weights: [{ date: "2026-11-25", weightKg: 81, at: after(60) }],
    };
    const file = changesFromRows(rows, NOW);
    await importChanges(into, file);
    // The server's answer stores the time it took, never one ahead of its clock.
    const stored = (await readExportRows(into)).weights[0]!;
    expect(stored.at).toBe(NOW);
    await recordChanges(into, [
      { kind: "weight", date: "2026-11-25", weightKg: 79, at: after(10) },
    ]);
    expect((await importChanges(into, file)).written).toBe(0);
    expect((await readExportRows(into)).weights[0]?.weightKg).toBe(79);
  });

  it("a newer edit of a set lands over the older one held here", async () => {
    await recordChanges(into, [
      { ...(fixture.find((c) => c.kind === "set" && c.field === "create") as Change), at: T(33) },
      {
        kind: "set",
        id: SET1,
        workoutId: W,
        field: "values",
        weightKg: 55,
        reps: 9,
        seconds: null,
        rir: 3,
        at: T(34),
      },
    ]);
    await importChanges(into, await fileOf(from));
    const set = (await readExportRows(into)).sets.find((s) => s.id === SET1);
    expect(set).toMatchObject({ weightKg: 62.5, reps: 7, rir: 1, fieldsAt: T(36) });
  });

  it("leaves a refused slot change out and imports the rest", async () => {
    // Reps in seconds against a slot counted in repetitions: the merge refuses it.
    const refused: Change = {
      kind: "programSlot",
      id: BENCH,
      field: "reps",
      value: [30, 45],
      measure: "seconds",
      at: T(60),
    };
    const counts = await importChanges(into, [
      { kind: "weight", date: "2026-11-21", weightKg: 80, at: T(59) },
      refused,
    ]);
    expect(counts).toEqual({ written: 1, refused: 1, entries: 1, efforts: 0 });
    const rows = await readExportRows(into);
    expect(rows.weights.map((w) => w.weightKg)).toEqual([80]);
    expect(rows.programSlots).toEqual([]);
    expect((await readOutbox(into)).map((e) => e.change.kind)).toEqual(["weight"]);
  });

  it("a fault inside the write leaves the store as it was", async () => {
    await recordChanges(into, [{ kind: "weight", date: "2026-11-01", weightKg: 82, at: T(1) }]);
    const [rows, queue] = [await readExportRows(into), await readOutbox(into)];
    const put = IDBObjectStore.prototype.put;
    let calls = 0;
    vi.spyOn(IDBObjectStore.prototype, "put").mockImplementation(function (
      this: IDBObjectStore,
      ...args: Parameters<IDBObjectStore["put"]>
    ) {
      if (++calls === 6) throw new Error("disk full");
      return put.apply(this, args);
    });
    await expect(importChanges(into, await fileOf(from))).rejects.toThrow("disk full");
    vi.restoreAllMocks();
    expect(await readExportRows(into)).toEqual(rows);
    expect(await readOutbox(into)).toEqual(queue);
  });
});

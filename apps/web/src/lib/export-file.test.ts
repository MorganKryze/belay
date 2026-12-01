import { readExportFile } from "@belay/shared/sync/export/format";
import type { Change } from "@belay/shared/sync/schema";
import { sessionByCode, starterProgram } from "@belay/shared/training/program";
import { seedId } from "@belay/shared/training/stored-program";
import { IDBFactory, IDBObjectStore } from "fake-indexeddb";
import { afterEach, beforeEach, describe, expect, it, vi } from "vitest";
import { answer } from "@/test/answer";
import { type AccountDb, applyServer, openAccountDb, readOutbox, recordChanges } from "@/sync/db";
import { readExportRows } from "@/sync/db-export";
import i18n from "../i18n";
import "../i18n/lazy";
import {
  applyImport,
  buildExport,
  importedSentence,
  previewImport,
  saveExport,
} from "./export-file";

const saveDocument = vi.fn();
vi.mock("@/native/plugin", () => ({ BelayNative: { saveDocument } }));

const ORIGIN = "https://belay.example.org";
const ME = "0199c3a2-0000-7000-8000-000000000001";
const OTHER = "0199c3a2-0000-7000-8000-000000000002";
const WORKOUT_1 = "0199c3a2-7b1e-7cc0-8f3e-2d4b5a6c7d01";
const WORKOUT_2 = "0199c3a2-7b1e-7cc0-8f3e-2d4b5a6c7d02";
const BENCH = seedId(0x101);
const NOW = new Date(Date.UTC(2026, 10, 26, 9, 0));
const T = (m: number) => new Date(Date.UTC(2026, 10, 20, 7, m)).toISOString();
const weighIn: Change = { kind: "weight", date: "2026-11-20", weightKg: 80.4, at: T(1) };
const app = { platform: "web", version: "1.0.0" } as const;
const instance = (account: string) => ({ kind: "instance", origin: ORIGIN, account }) as const;

let db: AccountDb;
let other: AccountDb;
beforeEach(async () => {
  indexedDB = new IDBFactory();
  db = await openAccountDb("here");
  other = await openAccountDb("there");
});

afterEach(() => vi.restoreAllMocks());

// A complete sync lands on the store at `at`, so its file is not behind.
const synced = (store: AccountDb, at = new Date(T(0))) => applyServer(store, [], answer(), at);
const exportOf = async (store: AccountDb, account = OTHER, sync = true) => {
  if (sync) await synced(store);
  return buildExport(store, { source: instance(account), app, lang: "fr", now: NOW });
};
const here = { origin: ORIGIN, account: ME };
// What the store holds and queues, to show nothing was written.
const state = async (store: AccountDb) => [await readExportRows(store), await readOutbox(store)];

describe("building the export file", () => {
  it("writes a file the reader takes back, named in the app's language", async () => {
    await recordChanges(db, [weighIn]);
    const file = await buildExport(db, { source: instance(ME), app, lang: "fr", now: NOW });
    expect(file.name).toBe("Belay — tes données — 26 nov. 2026.json");
    const read = readExportFile(file.text, "UTC");
    expect(read.ok && read.file.rows).toEqual(await readExportRows(db));
    expect(read.ok && read.file).toMatchObject({ exportedAt: NOW.toISOString(), app });
  });

  it("says it is behind while changes are queued or no complete sync has landed", async () => {
    expect((await exportOf(db, ME, false)).behind).toBe(true);
    expect(await exportOf(db, ME)).toMatchObject({ behind: false, lastSync: T(0) });
    await recordChanges(db, [weighIn]);
    expect((await exportOf(db, ME, false)).behind).toBe(true);
  });

  it("keeps the time of the last sync that left nothing waiting and nothing more to pull", async () => {
    await applyServer(db, [], answer({ hasMore: true }), new Date(T(1)));
    expect((await exportOf(db, ME, false)).lastSync).toBeNull();
    await recordChanges(db, [weighIn]);
    await applyServer(db, [], answer(), new Date(T(2)));
    expect((await exportOf(db, ME, false)).lastSync).toBeNull();
    await applyServer(db, await readOutbox(db), answer(), new Date(T(3)));
    const built = await exportOf(db, ME, false);
    expect(built).toMatchObject({ behind: false, lastSync: T(3) });
    expect(JSON.parse(built.text)).toMatchObject({ lastSync: T(3) });
  });

  it("counts the queue as it read the rows, whatever is sent meanwhile", async () => {
    await recordChanges(db, [weighIn]);
    const getAll = IDBObjectStore.prototype.getAll;
    // The engine sends the queue while the file is being built.
    vi.spyOn(IDBObjectStore.prototype, "getAll").mockImplementation(function (
      this: IDBObjectStore,
      ...args: Parameters<IDBObjectStore["getAll"]>
    ) {
      if (this.name === "programSlots") void db.clear("outbox");
      return getAll.apply(this, args);
    });
    const built = await exportOf(db, ME);
    expect(JSON.parse(built.text)).toMatchObject({ rows: { weights: [{ weightKg: 80.4 }] } });
    expect(built.behind).toBe(true);
  });
});

describe("previewing an import", () => {
  it("a file from another account of this instance is flagged before anything is written", async () => {
    await recordChanges(other, [weighIn]);
    const before = await state(db);
    const preview = await previewImport(db, (await exportOf(other)).text, here);
    expect(preview).toMatchObject({ ok: true, otherAccount: true });
    expect(await state(db)).toEqual(before);
    const mine = await previewImport(db, (await exportOf(other, ME)).text, here);
    expect(mine).toMatchObject({ ok: true, otherAccount: false });
  });

  it("counts what the file holds and the values both sides hold otherwise", async () => {
    await recordChanges(other, [weighIn]);
    await recordChanges(db, [{ ...weighIn, weightKg: 81, at: T(2) }]);
    const preview = await previewImport(db, (await exportOf(other)).text, here);
    expect(preview).toMatchObject({
      ok: true,
      counts: { weighIns: 1 },
      held: { weighIns: 1 },
      overlap: { count: 1, values: [{ kind: "weights", key: "2026-11-20" }] },
    });
  });

  it("counts as already here only the file's rows this device holds", async () => {
    await recordChanges(other, [weighIn]);
    await recordChanges(db, [
      { ...weighIn, weightKg: 81, at: T(2) },
      { ...weighIn, date: "2026-11-19", at: T(2) },
    ]);
    const preview = await previewImport(db, (await exportOf(other)).text, here);
    expect(preview).toMatchObject({ ok: true, held: { weighIns: 1 } });
  });

  it("counts entries as the queue does, before and after the import, and none the second time", async () => {
    // Two measures of one day are one entry; with the weigh-in, two.
    await recordChanges(other, [
      weighIn,
      { kind: "measure", date: "2026-11-20", field: "waist", value: 80, at: T(1) },
      { kind: "measure", date: "2026-11-20", field: "neck", value: 38, at: T(1) },
    ]);
    const text = (await exportOf(other)).text;
    const first = await previewImport(db, text, here);
    expect(first).toMatchObject({ ok: true, entries: 2 });
    if (!first.ok) return;
    expect(await applyImport(db, first.changes)).toMatchObject({ entries: 2 });
    expect(await previewImport(db, text, here)).toMatchObject({ ok: true, entries: 0 });
  });

  it.each([0, 1, 2])("says how many sessions' efforts come with the file: %i", async (n) => {
    const file = JSON.parse((await exportOf(other)).text) as { rows: Record<string, unknown> };
    const session = (id: string) => ({
      id,
      sessionCode: "A",
      sessionName: "Poussée",
      plan: [...sessionByCode("A", starterProgram)!.slots],
      planAt: null,
      startedAt: T(2),
      startedAtAt: null,
      endedAt: T(10),
      endedAtAt: T(10),
      note: null,
      noteAt: null,
      exerciseNotes: {},
      exerciseNotesAt: null,
      removed: false,
      removedAt: null,
    });
    file.rows.workouts = [WORKOUT_1, WORKOUT_2].map(session);
    file.rows.efforts = [WORKOUT_1, WORKOUT_2]
      .slice(0, n)
      .map((workoutId) => ({ workoutId, floor: 4 }));
    const preview = await previewImport(db, JSON.stringify(file), here);
    expect(preview).toMatchObject({ ok: true, efforts: n });
    if (!preview.ok) return;
    await applyImport(db, preview.changes);
    const again = await previewImport(db, JSON.stringify(file), here);
    expect(again).toMatchObject({ ok: true, efforts: 0 });
  });

  it("counts no effort for a session whose effort the file clears", async () => {
    const file = JSON.parse((await exportOf(other)).text) as { rows: Record<string, unknown> };
    file.rows.workouts = [
      {
        id: WORKOUT_1,
        sessionCode: "A",
        sessionName: "Poussée",
        plan: [...sessionByCode("A", starterProgram)!.slots],
        planAt: null,
        startedAt: T(2),
        startedAtAt: null,
        endedAt: T(10),
        endedAtAt: T(10),
        note: null,
        noteAt: null,
        effort: null,
        effortAt: T(11),
        exerciseNotes: {},
        exerciseNotesAt: null,
        removed: false,
        removedAt: null,
      },
    ];
    const preview = await previewImport(db, JSON.stringify(file), here);
    expect(preview).toMatchObject({ ok: true, efforts: 0 });
  });

  it.each([
    ["a later version", (f: Record<string, unknown>) => ({ ...f, version: 2 }), "later_version"],
    ["a non-Belay file", () => ({ hello: "world" }), "not_belay"],
  ])("%s writes nothing", async (_, edit, reason) => {
    await recordChanges(other, [weighIn]);
    const file = JSON.parse((await exportOf(other)).text) as Record<string, unknown>;
    const before = await state(db);
    expect(await previewImport(db, JSON.stringify(edit(file)), here)).toEqual({
      ok: false,
      reason,
    });
    expect(await state(db)).toEqual(before);
  });

  it("counts a slot change the merge would refuse, and the import writes the rest", async () => {
    await recordChanges(other, [
      weighIn,
      { kind: "programSlot", id: BENCH, field: "sets", value: 4, at: T(3) },
    ]);
    // A file whose slot was counted in seconds: its rep range cannot land on this repetitions slot.
    const file = JSON.parse((await exportOf(other)).text) as {
      rows: { programSlots: Record<string, unknown>[] };
    };
    Object.assign(file.rows.programSlots[0]!, {
      measure: "seconds",
      repRange: [30, 45],
      repsAt: T(4),
      warmupSets: 0,
    });
    const before = await state(db);
    const preview = await previewImport(db, JSON.stringify(file), here);
    expect(preview).toMatchObject({ ok: true, refused: 1 });
    expect(await state(db)).toEqual(before);
    if (!preview.ok) return;
    await applyImport(db, preview.changes);
    const rows = await readExportRows(db);
    expect(rows.weights).toHaveLength(1);
    expect(rows.programSlots[0]).toMatchObject({ sets: 4, measure: null });
  });

  it("a file whose only new value clears an effort is written, and the clear lands", async () => {
    const session: Change[] = [
      {
        kind: "workout",
        id: WORKOUT_1,
        field: "start",
        sessionCode: "A",
        plan: [...sessionByCode("A", starterProgram)!.slots],
        startedAt: T(2),
        at: T(2),
      },
      { kind: "workout", id: WORKOUT_1, field: "ended", value: T(10), at: T(10) },
      { kind: "workout", id: WORKOUT_1, field: "effort", value: 3, at: T(11) },
    ];
    await recordChanges(db, session);
    await recordChanges(other, session);
    await recordChanges(other, [
      { kind: "workout", id: WORKOUT_1, field: "effort", value: null, at: T(12) },
    ]);
    const preview = await previewImport(db, (await exportOf(other)).text, here);
    expect(preview).toMatchObject({ ok: true, written: 1, entries: 0, efforts: 0 });
    if (!preview.ok) return;
    await applyImport(db, preview.changes);
    expect((await readExportRows(db)).workouts[0]).toMatchObject({ effort: null });
  });

  it("imports a day the preview showed, whatever this device's date", async () => {
    // Written where the day had already begun: tomorrow for this device.
    const ahead: Change = { kind: "weight", date: "2026-11-27", weightKg: 79, at: T(5) };
    await recordChanges(other, [ahead]);
    const preview = await previewImport(db, (await exportOf(other)).text, here);
    expect(preview).toMatchObject({ ok: true, counts: { weighIns: 1 } });
    if (!preview.ok) return;
    expect(await applyImport(db, preview.changes)).toMatchObject({ entries: 1 });
    expect((await readExportRows(db)).weights.map((w) => w.date)).toEqual(["2026-11-27"]);
  });
});

describe("saving the file on Android", () => {
  const file = { name: "Belay — tes données — 26 nov. 2026.json", text: "{}" };
  afterEach(() => saveDocument.mockReset());

  it("hands the picker the plain name and the text, once, and counts it once written", async () => {
    saveDocument.mockResolvedValue({ saved: true });
    expect(await saveExport(file, true)).toBe("saved");
    expect(saveDocument).toHaveBeenCalledExactlyOnceWith({ ...file, mime: "application/json" });
  });

  it("a picker closed is no file saved", async () => {
    saveDocument.mockResolvedValue({ saved: false });
    expect(await saveExport(file, true)).toBe("cancelled");
  });

  it("a write the system refuses is no file saved and fails", async () => {
    saveDocument.mockRejectedValue(new Error("write failed"));
    await expect(saveExport(file, true)).rejects.toThrow("write failed");
  });

  it("a browser downloads it and never asks the plugin", async () => {
    URL.createObjectURL = () => "blob:export";
    URL.revokeObjectURL = () => {};
    const click = vi.spyOn(HTMLAnchorElement.prototype, "click").mockImplementation(() => {});
    expect(await saveExport(file, false)).toBe("saved");
    expect(click).toHaveBeenCalledOnce();
    expect(saveDocument).not.toHaveBeenCalled();
  });
});

describe("the imported sentence", () => {
  const sentence = async (lang: "en" | "fr", done: { entries: number; efforts: number }) => {
    await i18n.changeLanguage(lang);
    return importedSentence(i18n.t.bind(i18n), done);
  };
  afterEach(() => i18n.changeLanguage("en"));

  it.each([
    [{ entries: 0, efforts: 1 }, "1 effort importé.", "1 effort imported."],
    [{ entries: 0, efforts: 2 }, "2 efforts importés.", "2 efforts imported."],
    [{ entries: 1, efforts: 0 }, "1 saisie importée.", "1 entry imported."],
    [
      { entries: 2, efforts: 1 },
      "2 saisies importées. 1 effort importé.",
      "2 entries imported. 1 effort imported.",
    ],
    [{ entries: 0, efforts: 0 }, "0 saisie importée.", "0 entries imported."],
  ])("reads right for %j", async (done, french, english) => {
    expect(await sentence("fr", done)).toBe(french);
    expect(await sentence("en", done)).toBe(english);
  });
});

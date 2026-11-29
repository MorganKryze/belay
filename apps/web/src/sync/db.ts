import type { ISODate } from "@belay/shared/body/dates";
import type { IntakeLog } from "@belay/shared/body/intake";
import type { Measure } from "@belay/shared/body/measures";
import { EMPTY_PROFILE, type Profile } from "@belay/shared/body/profile";
import { isCreatineName } from "@belay/shared/body/supplements";
import { DEFAULT_TARGET, type TargetRange } from "@belay/shared/body/target";
import type { Weighing } from "@belay/shared/body/weighings";
import type { ExportRows } from "@belay/shared/sync/export/changes";
import { isNewer, mergeSlotInBatch } from "@belay/shared/sync/merge";
import type {
  ActiveProgramRow,
  ActivityRow,
  AnnotationRow,
  Change,
  IntakeRow,
  MeasureRow,
  ProfileRow,
  ProgramChange,
  ProgramRow,
  ProgramSessionChange,
  ProgramSessionRow,
  ProgramSlotChange,
  ProgramSlotRow,
  Rejected,
  SetChange,
  SetRow,
  StepsRow,
  SupplementLogRow,
  SupplementRow,
  SyncResponse,
  TargetRow,
  WeightRow,
  WorkoutRow,
} from "@belay/shared/sync/schema";
import { isValidChange } from "@belay/shared/sync/valid";
import type { Activity, StepsLog } from "@belay/shared/training/activities";
import { autoClose, type History, openWorkout } from "@belay/shared/training/rules";
import {
  isSessionName,
  type Program,
  type ProgramSession,
  type ProgramSlot,
  SEED,
  SLOT_FIELDS,
  type StoredPrograms,
  withSeed,
} from "@belay/shared/training/stored-program";
import { type DBSchema, type IDBPDatabase, type IDBPTransaction, openDB } from "idb";
import { isNative, readInstance } from "@/lib/platform";
import { localDbName } from "./local-account";

export type OutboxEntry = { id: number; change: Change };
// A change the server refused: out of the queue, kept until the person has read about it.
export type RejectedEntry = { id: number; change: Change; reason: Rejected["reason"] };
// A timed set counting down (spec §4.3): which row, its target, and when it ends; stopped early,
// `seconds` is what was held and it ends at the stop.
export type Chrono = { slotIndex: number; position: number; seconds: number; endsAt: string };
// The session open on this device: which one, the slot it shows, when its rest ends, the
// timed set counting down, if any, and since when it is paused. Local only, never sent: the
// sets are what syncs, and a resume moves the session's start instead of sending the pause.
export type ActiveSession = {
  workoutId: string;
  slotIndex: number;
  restEndsAt: string | null;
  chrono?: Chrono | null;
  pausedAt?: string | null; // absent or null: running
};

interface BelaySchema extends DBSchema {
  weights: { key: ISODate; value: WeightRow }; // a null weight is a deleted day
  // Each field with its own time, as on the server; null values are deleted ones.
  measures: { key: ISODate; value: MeasureRow };
  intake: { key: ISODate; value: IntakeRow };
  supplements: { key: string; value: SupplementRow }; // removed ones stay, with their ticks
  supplementLogs: { key: [string, ISODate]; value: SupplementLogRow };
  annotations: { key: string; value: AnnotationRow };
  steps: { key: ISODate; value: StepsRow }; // a null value is a deleted day
  activities: { key: string; value: ActivityRow }; // removed ones stay, as on the server
  workouts: { key: string; value: WorkoutRow }; // removed ones stay, as on the server
  sets: { key: string; value: SetRow; indexes: { workoutId: string } };
  activeSession: { key: "current"; value: ActiveSession };
  // "target": the loss range (version 1); "body": the profile.
  profile: { key: "target" | "body"; value: TargetRow | ProfileRow };
  // In the order the person entered things; the id is given by the store.
  outbox: { key: number; value: { id?: number; change: Change } };
  // "cursor": where the pull stands; "health.*": the iPhone app's Apple Health state.
  meta: { key: string; value: unknown };
  rejected: { key: number; value: { id?: number; change: Change; reason: Rejected["reason"] } };
  // Removed ones stay, as on the server; a starting row this device never wrote is read from the
  // seed, so these hold only what was written here or received.
  programs: { key: string; value: ProgramRow };
  programSessions: { key: string; value: ProgramSessionRow };
  programSlots: { key: string; value: ProgramSlotRow };
  activeProgram: { key: "current"; value: ActiveProgramRow };
}
export type AccountDb = IDBPDatabase<BelaySchema>;
type Store =
  | "weights"
  | "measures"
  | "intake"
  | "supplements"
  | "supplementLogs"
  | "annotations"
  | "steps"
  | "activities"
  | "workouts"
  | "sets"
  | "activeSession"
  | "profile"
  | "outbox"
  | "meta"
  | "rejected"
  | "programs"
  | "programSessions"
  | "programSlots"
  | "activeProgram";
type WriteTx = IDBPTransaction<BelaySchema, Store[], "readwrite">;
const ALL: Store[] = [
  "weights",
  "measures",
  "intake",
  "supplements",
  "supplementLogs",
  "annotations",
  "steps",
  "activities",
  "workouts",
  "sets",
  "activeSession",
  "profile",
  "outbox",
  "meta",
  "rejected",
  "programs",
  "programSessions",
  "programSlots",
  "activeProgram",
];

// One database per account: another account on this device never sees it, and nothing in
// it is ever sent under another identity. Signing out keeps it. In the iPhone app every instance
// shares the app's own origin, so the name also carries the instance: a cloned or restored server
// keeps its account ids, and one queue or pull cursor must never serve both. A browser keeps the
// name it always had, its origin being the instance's. A local account's store is named for its
// local id and for no instance, in a browser and in the app alike. The caller says which, never
// the device's kept id read late: a reopen must reach the same store it opened.
export const accountDbName = (userId: string, local = false) => {
  if (local) return localDbName(userId);
  return isNative() ? `belay.${userId}@${readInstance() ?? ""}` : `belay.${userId}`;
};

// `onLost` fires when this connection is gone for good (closed for another tab's schema upgrade,
// or terminated by the browser): every call on the handle would throw, so the caller reopens,
// unless `deleted`: another tab is erasing the database, and reopening would create it again.
export async function openAccountDb(
  userId: string,
  { onLost, local = false }: { onLost?: (lost?: { deleted: true }) => void; local?: boolean } = {},
): Promise<AccountDb> {
  return openDB<BelaySchema>(accountDbName(userId, local), 5, {
    // Each step adds stores and keeps every value and the queue of the earlier versions. A tab
    // still on an earlier version closes its connection when asked (`blocking` below, since M2a),
    // so the upgrade never waits on it.
    async upgrade(upgradeDb, oldVersion, _newVersion, tx) {
      if (oldVersion < 1) {
        upgradeDb.createObjectStore("weights", { keyPath: "date" });
        upgradeDb.createObjectStore("profile");
        upgradeDb.createObjectStore("outbox", { keyPath: "id", autoIncrement: true });
        upgradeDb.createObjectStore("meta");
      }
      if (oldVersion < 2) {
        upgradeDb.createObjectStore("rejected", { keyPath: "id", autoIncrement: true });
        upgradeDb.createObjectStore("measures", { keyPath: "date" });
        upgradeDb.createObjectStore("intake", { keyPath: "date" });
        upgradeDb.createObjectStore("supplements", { keyPath: "id" });
        upgradeDb.createObjectStore("supplementLogs", { keyPath: ["supplementId", "date"] });
        upgradeDb.createObjectStore("annotations", { keyPath: "id" });
      }
      // ponytail: sets are read whole (a few thousand a year) and filtered by the shared rules;
      // add an [exerciseId, doneAt] index if the history ever grows slow to read.
      if (oldVersion < 3) {
        upgradeDb.createObjectStore("workouts", { keyPath: "id" });
        const sets = upgradeDb.createObjectStore("sets", { keyPath: "id" });
        sets.createIndex("workoutId", "workoutId");
        upgradeDb.createObjectStore("activeSession");
      }
      if (oldVersion < 4) {
        upgradeDb.createObjectStore("steps", { keyPath: "date" });
        upgradeDb.createObjectStore("activities", { keyPath: "id" });
        // The sessions and sets kept so far gain their new fields, unwritten: a session's own
        // plan and start never changed, a set counted reps.
        if (oldVersion >= 3) {
          for (const w of await tx.objectStore("workouts").getAll())
            await tx
              .objectStore("workouts")
              .put({ ...w, planAt: w.planAt ?? null, startedAtAt: w.startedAtAt ?? null });
          for (const set of await tx.objectStore("sets").getAll())
            await tx.objectStore("sets").put({ ...set, seconds: set.seconds ?? null });
        }
      }
      if (oldVersion < 5) {
        upgradeDb.createObjectStore("programs", { keyPath: "id" });
        upgradeDb.createObjectStore("programSessions", { keyPath: "id" });
        upgradeDb.createObjectStore("programSlots", { keyPath: "id" });
        upgradeDb.createObjectStore("activeProgram");
        // The earlier versions moved their cursor past program rows and the session each workout
        // came from without keeping them: the next sync starts over and fetches everything.
        await tx.objectStore("meta").delete("cursor");
      }
    },
    // A future schema bump in another tab must not hang on this connection.
    blocking(_current, _blocked, event) {
      (event.target as IDBDatabase).close();
      onLost?.(event.newVersion === null ? { deleted: true } : undefined);
    },
    // The browser may terminate the connection (storage cleared, disk pressure).
    terminated() {
      onLost?.();
    },
  });
}

// Where each field of a change lives in its row.
const MEASURE = {
  waist: ["waistCm", "waistAt"],
  neck: ["neckCm", "neckAt"],
  hip: ["hipCm", "hipAt"],
} as const;
const INTAKE = { kcal: ["kcal", "kcalAt"], protein: ["proteinG", "proteinAt"] } as const;
const PROFILE = {
  formula: ["formula", "formulaAt"],
  birthYear: ["birthYear", "birthYearAt"],
  height: ["heightCm", "heightAt"],
} as const;
const emptyMeasure = (date: ISODate): MeasureRow => ({
  date,
  waistCm: null,
  waistAt: null,
  neckCm: null,
  neckAt: null,
  hipCm: null,
  hipAt: null,
});
const emptyIntake = (date: ISODate): IntakeRow => ({
  date,
  kcal: null,
  kcalAt: null,
  proteinG: null,
  proteinAt: null,
});
const EMPTY_PROFILE_ROW: ProfileRow = {
  formula: null,
  formulaAt: null,
  birthYear: null,
  birthYearAt: null,
  heightCm: null,
  heightAt: null,
};
type Fields = Record<string, unknown>;
const set = <R>(row: R, [value, at]: readonly [string, string], v: unknown, a: string | null) =>
  ({ ...row, [value]: v, [at]: a }) as R;

const emptyActivity = (
  id: string,
): Omit<ActivityRow, "date" | "type" | "durationMin" | "fieldsAt"> => ({
  id,
  cardioType: null,
  climbStyle: null,
  climbRuns: null,
  climbGrade: null,
  climbColor: null,
  removed: false,
  removedAt: null,
});

const PROGRAM_STORE = {
  program: "programs",
  programSession: "programSessions",
  programSlot: "programSlots",
} as const;
type ProgramKind = keyof typeof PROGRAM_STORE;
type ProgramRowOf = {
  program: ProgramRow;
  programSession: ProgramSessionRow;
  programSlot: ProgramSlotRow;
};
// The fields each kind's changes write one at a time, each with its time (`${field}At`), the
// removal too.
const PROGRAM_FIELDS = {
  program: ["name", "schedule"],
  programSession: ["name", "place"],
  programSlot: [...Object.keys(SLOT_FIELDS), "exercise", "rule", "position"],
};
const unwritten = (kind: ProgramKind) =>
  Object.fromEntries([...PROGRAM_FIELDS[kind], "removed"].map((f) => [`${f}At`, null]));
// A row as the server writes it at its creation or seeds it: every field unwritten until a change
// of its own, as a session's start; a slot with no measure counts repetitions.
const created = (kind: ProgramKind, record: { id: string; measure?: "seconds" | null }) => ({
  removed: false,
  ...record,
  ...unwritten(kind),
  ...(kind === "programSlot" && { measure: record.measure ?? null }),
});
function seedRow(kind: ProgramKind, id: string): object | undefined {
  const seed = { program: SEED.programs, programSession: SEED.sessions, programSlot: SEED.slots };
  const record = (seed[kind] as readonly { id: string }[]).find((r) => r.id === id);
  return record && created(kind, record);
}
// A program row as this device holds it: written here or received, else the starting row with
// every field unwritten, as the server seeds it.
async function programRow<K extends ProgramKind>(
  tx: WriteTx,
  kind: K,
  id: string,
): Promise<ProgramRowOf[K] | undefined> {
  const stored = (await tx.objectStore(PROGRAM_STORE[kind]).get(id)) as ProgramRowOf[K] | undefined;
  return stored ?? (seedRow(kind, id) as ProgramRowOf[K] | undefined);
}

// The time of the field a change writes, as this device holds it; null: never written here.
async function localAt(tx: WriteTx, change: Change): Promise<string | null> {
  switch (change.kind) {
    case "weight":
      return (await tx.objectStore("weights").get(change.date))?.at ?? null;
    case "target":
      return ((await tx.objectStore("profile").get("target")) as TargetRow | undefined)?.at ?? null;
    case "measure": {
      const row = (await tx.objectStore("measures").get(change.date)) as Fields | undefined;
      return (row?.[MEASURE[change.field][1]] as string | null) ?? null;
    }
    case "intake": {
      const row = (await tx.objectStore("intake").get(change.date)) as Fields | undefined;
      return (row?.[INTAKE[change.field][1]] as string | null) ?? null;
    }
    case "profile": {
      const row = (await tx.objectStore("profile").get("body")) as Fields | undefined;
      return (row?.[PROFILE[change.field][1]] as string | null) ?? null;
    }
    case "supplement": {
      const row = await tx.objectStore("supplements").get(change.id);
      return (change.field === "name" ? row?.nameAt : row?.removedAt) ?? null;
    }
    case "supplementLog":
      return (
        (await tx.objectStore("supplementLogs").get([change.supplementId, change.date]))?.at ?? null
      );
    case "annotation": {
      const row = await tx.objectStore("annotations").get(change.id);
      return (change.field === "fields" ? row?.fieldsAt : row?.removedAt) ?? null;
    }
    case "steps":
      return (await tx.objectStore("steps").get(change.date))?.stepsAt ?? null;
    case "activity": {
      const row = await tx.objectStore("activities").get(change.id);
      return (change.field === "fields" ? row?.fieldsAt : row?.removedAt) ?? null;
    }
    case "workout": {
      const row = await tx.objectStore("workouts").get(change.id);
      switch (change.field) {
        case "start":
          return row ? change.at : null; // written once: a start never overwrites a session
        case "plan":
          return row?.planAt ?? null;
        case "startedAt":
          return row?.startedAtAt ?? null;
        case "ended":
          return row?.endedAtAt ?? null;
        case "note":
          return row?.noteAt ?? null;
        case "exerciseNotes":
          return row?.exerciseNotesAt ?? null;
        case "removed":
          return row?.removedAt ?? null;
      }
      return null;
    }
    case "set": {
      const row = await tx.objectStore("sets").get(change.id);
      if (change.field === "create") return row ? change.at : null; // written once
      return (change.field === "values" ? row?.fieldsAt : row?.removedAt) ?? null;
    }
    case "activeProgram":
      return (await tx.objectStore("activeProgram").get("current"))?.at ?? null;
    case "program":
    case "programSession":
    case "programSlot": {
      const row = (await programRow(tx, change.kind, change.id)) as Fields | undefined;
      if (change.field === "create") return row ? change.at : null; // written once
      return (row?.[`${change.field}At`] as string | null | undefined) ?? null;
    }
  }
}

// The slot times written so far in one batch: the changes recorded together, or the queue
// replayed over the server's rows, which the server receives as one batch.
type BatchTimes = Set<string>;

// Writes what a change says into the device's copy, the way the server merges it.
async function applyLocal(
  tx: WriteTx,
  change: Change,
  batch: BatchTimes = new Set(),
): Promise<boolean | undefined> {
  switch (change.kind) {
    case "weight":
      await tx
        .objectStore("weights")
        .put({ date: change.date, weightKg: change.weightKg, at: change.at });
      return;
    case "target":
      await tx
        .objectStore("profile")
        .put({ minPct: change.minPct, maxPct: change.maxPct, at: change.at }, "target");
      return;
    case "measure": {
      const store = tx.objectStore("measures");
      const row = (await store.get(change.date)) ?? emptyMeasure(change.date);
      await store.put(set(row, MEASURE[change.field], change.value, change.at));
      return;
    }
    case "intake": {
      const store = tx.objectStore("intake");
      const row = (await store.get(change.date)) ?? emptyIntake(change.date);
      await store.put(set(row, INTAKE[change.field], change.value, change.at));
      return;
    }
    case "profile": {
      const store = tx.objectStore("profile");
      const row = ((await store.get("body")) as ProfileRow | undefined) ?? EMPTY_PROFILE_ROW;
      await store.put(set(row, PROFILE[change.field], change.value, change.at), "body");
      return;
    }
    case "supplement": {
      const store = tx.objectStore("supplements");
      const row = await store.get(change.id);
      if (change.field === "name")
        await store.put({
          ...(row ?? {
            id: change.id,
            // From the first name, unless the change says otherwise, as the server decides it.
            kind: (change.creatine ?? isCreatineName(change.value)) ? "creatine" : "other",
            removed: false,
            removedAt: null,
          }),
          name: change.value,
          nameAt: change.at,
        });
      else if (row) await store.put({ ...row, removed: change.value, removedAt: change.at });
      return;
    }
    case "supplementLog":
      await tx.objectStore("supplementLogs").put({
        supplementId: change.supplementId,
        date: change.date,
        taken: change.taken,
        at: change.at,
      });
      return;
    case "annotation": {
      const store = tx.objectStore("annotations");
      const row = await store.get(change.id);
      if (change.field === "fields")
        await store.put({
          ...(row ?? { removed: false, removedAt: null }),
          id: change.id,
          date: change.date,
          type: change.type,
          label: change.label,
          fieldsAt: change.at,
        });
      else if (row) await store.put({ ...row, removed: change.value, removedAt: change.at });
      return;
    }
    case "steps":
      await tx
        .objectStore("steps")
        .put({ date: change.date, steps: change.value, stepsAt: change.at });
      return;
    case "activity": {
      const store = tx.objectStore("activities");
      const row = await store.get(change.id);
      if (change.field === "fields")
        await store.put({
          ...(row ?? emptyActivity(change.id)),
          date: change.date,
          type: change.type,
          durationMin: change.durationMin,
          cardioType: change.cardioType,
          climbStyle: change.climbStyle,
          climbRuns: change.climbRuns,
          climbGrade: change.climbGrade,
          climbColor: change.climbColor,
          fieldsAt: change.at,
        });
      else if (row) await store.put({ ...row, removed: change.value, removedAt: change.at });
      return;
    }
    case "workout": {
      const store = tx.objectStore("workouts");
      const row = await store.get(change.id);
      if (change.field === "start") {
        if (!row)
          await store.put({
            id: change.id,
            sessionCode: change.sessionCode,
            // Absent from a start that recorded none (an older phone's, still queued).
            ...(change.sessionId !== undefined && { sessionId: change.sessionId }),
            ...(change.sessionName !== undefined && { sessionName: change.sessionName }),
            plan: change.plan,
            planAt: null,
            startedAt: change.startedAt,
            startedAtAt: null,
            endedAt: null,
            endedAtAt: null,
            note: null,
            noteAt: null,
            exerciseNotes: {},
            exerciseNotesAt: null,
            removed: false,
            removedAt: null,
          });
        return;
      }
      if (!row) return;
      await store.put(
        change.field === "plan"
          ? { ...row, plan: change.value, planAt: change.at }
          : change.field === "startedAt"
            ? { ...row, startedAt: change.value, startedAtAt: change.at }
            : change.field === "ended"
              ? { ...row, endedAt: change.value, endedAtAt: change.at }
              : change.field === "note"
                ? { ...row, note: change.value, noteAt: change.at }
                : change.field === "exerciseNotes"
                  ? { ...row, exerciseNotes: change.value, exerciseNotesAt: change.at }
                  : { ...row, removed: change.value, removedAt: change.at },
      );
      return;
    }
    case "set":
      await applySet(tx, change);
      return;
    case "activeProgram":
      await tx
        .objectStore("activeProgram")
        .put({ programId: change.programId, at: change.at }, "current");
      return;
    case "program":
    case "programSession":
    case "programSlot": {
      // Built by the editor on the row it shows, it is never refused: if it is, nothing is kept.
      const outcome = await applyProgram(tx, change, batch);
      if (outcome === null) throw new RangeError("invalid change");
      return outcome === "written";
    }
  }
}

// A creation writes its row once; a field change writes its value and time, a slot's merged as on
// the server (mergeSlotInBatch). "kept": nothing written, the row holding a later time or the
// change already. Null: the server refuses it, a rep range or warm-ups written for another
// measure than the slot's. A row this device holds nowhere is left alone.
async function applyProgram(
  tx: WriteTx,
  change: ProgramChange | ProgramSessionChange | ProgramSlotChange,
  batch: BatchTimes,
): Promise<"written" | "kept" | null> {
  const row = await programRow(tx, change.kind, change.id);
  const { kind, field, at, ...values } = change;
  let next: object | null | undefined;
  if (field === "create") next = row ?? created(kind, values);
  else if (change.kind === "programSlot")
    next = row && mergeSlotInBatch(row as ProgramSlotRow, change, batch);
  else
    next = row && {
      ...row,
      ...("value" in values ? { [field]: values.value } : values),
      [`${field}At`]: at,
    };
  if (next === null) return null;
  if (!next || next === row) return "kept";
  await tx.objectStore(PROGRAM_STORE[kind]).put(next as never);
  return "written";
}

async function applySet(tx: WriteTx, change: SetChange): Promise<void> {
  const store = tx.objectStore("sets");
  const row = await store.get(change.id);
  if (change.field === "create") {
    if (!row)
      await store.put({
        id: change.id,
        workoutId: change.workoutId,
        slotIndex: change.slotIndex,
        position: change.position,
        exerciseId: change.exerciseId,
        warmup: change.warmup,
        weightKg: change.weightKg,
        reps: change.reps,
        seconds: change.seconds ?? null, // absent from a change queued before timed sets
        rir: change.rir,
        doneAt: change.doneAt,
        fieldsAt: change.at,
        removed: false,
        removedAt: null,
      });
    return;
  }
  if (!row) return;
  await store.put(
    change.field === "values"
      ? {
          ...row,
          weightKg: change.weightKg,
          reps: change.reps,
          seconds: change.seconds ?? null,
          rir: change.rir,
          fieldsAt: change.at,
        }
      : { ...row, removed: change.value, removedAt: change.at },
  );
}

// The value a refused change put on screen goes, unless something later replaced it; the
// server sends back what it holds for that key, if anything, in the same answer.
async function revert(tx: WriteTx, change: Change): Promise<void> {
  if ((await localAt(tx, change)) !== change.at) return;
  switch (change.kind) {
    case "weight":
      return tx.objectStore("weights").delete(change.date);
    case "target":
      return tx.objectStore("profile").delete("target");
    case "measure": {
      const row = await tx.objectStore("measures").get(change.date);
      if (row) await tx.objectStore("measures").put(set(row, MEASURE[change.field], null, null));
      return;
    }
    case "intake": {
      const row = await tx.objectStore("intake").get(change.date);
      if (row) await tx.objectStore("intake").put(set(row, INTAKE[change.field], null, null));
      return;
    }
    case "profile": {
      const row = (await tx.objectStore("profile").get("body")) as ProfileRow;
      await tx.objectStore("profile").put(set(row, PROFILE[change.field], null, null), "body");
      return;
    }
    case "supplement": {
      const row = (await tx.objectStore("supplements").get(change.id))!;
      if (change.field === "name") return tx.objectStore("supplements").delete(change.id);
      await tx.objectStore("supplements").put({ ...row, removed: false, removedAt: null });
      return;
    }
    case "supplementLog":
      return tx.objectStore("supplementLogs").delete([change.supplementId, change.date]);
    case "annotation": {
      const row = (await tx.objectStore("annotations").get(change.id))!;
      if (change.field === "fields") return tx.objectStore("annotations").delete(change.id);
      await tx.objectStore("annotations").put({ ...row, removed: false, removedAt: null });
      return;
    }
    case "steps":
      return tx.objectStore("steps").delete(change.date);
    case "activity": {
      const row = (await tx.objectStore("activities").get(change.id))!;
      if (change.field === "fields") return tx.objectStore("activities").delete(change.id);
      await tx.objectStore("activities").put({ ...row, removed: false, removedAt: null });
      return;
    }
    case "workout": {
      // A refused start takes its session away; a refused field goes back to unwritten, and the
      // server sends what it holds, if anything (a refused plan or start time keeps the value
      // shown until the server's row replaces it).
      if (change.field === "start") return tx.objectStore("workouts").delete(change.id);
      const row = (await tx.objectStore("workouts").get(change.id))!;
      await tx
        .objectStore("workouts")
        .put(
          change.field === "plan"
            ? { ...row, planAt: null }
            : change.field === "startedAt"
              ? { ...row, startedAtAt: null }
              : change.field === "ended"
                ? { ...row, endedAt: null, endedAtAt: null }
                : change.field === "note"
                  ? { ...row, note: null, noteAt: null }
                  : change.field === "exerciseNotes"
                    ? { ...row, exerciseNotes: {}, exerciseNotesAt: null }
                    : { ...row, removed: false, removedAt: null },
        );
      return;
    }
    case "set": {
      if (change.field === "create") return tx.objectStore("sets").delete(change.id);
      const row = (await tx.objectStore("sets").get(change.id))!;
      // A refused correction is replaced by the stored set, which the server sends back.
      if (change.field === "removed")
        await tx.objectStore("sets").put({ ...row, removed: false, removedAt: null });
      return;
    }
    case "activeProgram":
      return tx.objectStore("activeProgram").delete("current");
    case "program":
    case "programSession":
    case "programSlot": {
      // A refused creation takes its row away; a refused field goes back to unwritten, its value
      // shown until the server's row, sent back in the same answer, replaces it; a refused
      // removal or restore is taken back.
      const store = tx.objectStore(PROGRAM_STORE[change.kind]);
      if (change.field === "create") return store.delete(change.id);
      const row = (await programRow(tx, change.kind, change.id))!;
      await store.put({
        ...row,
        [`${change.field}At`]: null,
        ...(change.field === "removed" && { removed: !change.value }),
      });
      return;
    }
  }
}

// The values and their changes in one transaction: what the screen shows is always queued. A
// change outside the contract never enters the queue: the server would refuse it.
// ponytail: no compaction, a weigh-in rewritten three times is three changes, all idempotent.
// Upgrade: fold the changes of one key before sending, if a queue grows past a few hundred.
// `active` (a session open on this device, or null for none) is written in the same transaction.
export async function recordChanges(
  db: AccountDb,
  changes: readonly Change[],
  { active, written }: { active?: ActiveSession | null; written?: "some" } = {},
): Promise<void> {
  await write(db, (tx) => recordInTx(tx, changes, { active, written }));
}

// recordChanges' body, inside a transaction the caller holds.
async function recordInTx(
  tx: WriteTx,
  changes: readonly Change[],
  { active, written }: { active?: ActiveSession | null; written?: "some" },
): Promise<void> {
  if (!changes.every(isValidChange)) throw new RangeError("invalid change");
  const batch: BatchTimes = new Set();
  let wrote = false;
  for (const written of changes) {
    const change =
      written.kind === "workout" && written.field === "start"
        ? await withSessionName(tx, written)
        : written;
    if ((await applyLocal(tx, change, batch)) !== false) wrote = true;
    await tx.objectStore("outbox").add({ change });
  }
  // Asked for an undo: every change kept by rows holding later times, built on a view another
  // tab has moved past, so nothing is undone.
  if (written === "some" && !wrote) throw new RangeError("nothing written");
  if (active === null) await tx.objectStore("activeSession").delete("current");
  else if (active) await tx.objectStore("activeSession").put(active, "current");
}

// What an import would do: the changes it writes and those the merge refuses, a rep range or
// warm-ups written for another measure than the slot's. A refusal is left out, never queued, and
// the rest still lands.
// `entries`: what was written, counted as the queue counts entries (a session with its sets is one).
export type Imported = { written: number; refused: number; entries: number };

// An import or an attach: changes that carry their own times, from a file or another store. In
// one write, all or none; each goes through the same merge as a local write, but only where it is
// later than what this store holds, so an older file never replaces a later value and a second
// import queues nothing. A start keeps the name it was saved with. No day is checked against this
// device's date: the file was read whole before, and imports what its preview showed. With `dry`,
// nothing is kept: the preview's counts.
export async function importChanges(
  db: AccountDb,
  changes: readonly Change[],
  { dry = false }: { dry?: boolean } = {},
): Promise<Imported> {
  if (!changes.every(isValidChange)) throw new RangeError("invalid change");
  const counts: Imported = { written: 0, refused: 0, entries: 0 };
  const entries = new Set<string>();
  const rollback = new Error("dry run");
  try {
    await write(db, async (tx) => {
      const batch: BatchTimes = new Set();
      for (const change of changes) {
        if (!isNewer(change.at, await localAt(tx, change))) continue;
        const outcome =
          change.kind === "program" ||
          change.kind === "programSession" ||
          change.kind === "programSlot"
            ? await applyProgram(tx, change, batch)
            : await applyLocal(tx, change, batch);
        if (outcome === null) counts.refused++;
        if (outcome === null || outcome === "kept") continue;
        await tx.objectStore("outbox").add({ change });
        counts.written++;
        entries.add(entryOf(change));
      }
      counts.entries = entries.size;
      if (dry) throw rollback;
    });
  } catch (error) {
    if (error !== rollback) throw error;
  }
  return counts;
}

// Every record of the store, as an export writes it; no device state (queue, open session).
export const readExportRows = async (db: AccountDb) => (await readExportState(db)).rows;

// The rows and the count of changes still queued, read together: a send in between cannot make
// a file look complete.
export async function readExportState(
  db: AccountDb,
): Promise<{ rows: ExportRows; queued: number; lastSync: string | null }> {
  const tx = db.transaction(ALL);
  const queued = tx.objectStore("outbox").count();
  const lastSync = tx.objectStore("meta").get("lastSync") as Promise<string | undefined>;
  const [weights, measures, intake, supplements, supplementLogs, annotations, steps] =
    await Promise.all([
      tx.objectStore("weights").getAll(),
      tx.objectStore("measures").getAll(),
      tx.objectStore("intake").getAll(),
      tx.objectStore("supplements").getAll(),
      tx.objectStore("supplementLogs").getAll(),
      tx.objectStore("annotations").getAll(),
      tx.objectStore("steps").getAll(),
    ]);
  const [activities, workouts, sets, programs, programSessions, programSlots] = await Promise.all([
    tx.objectStore("activities").getAll(),
    tx.objectStore("workouts").getAll(),
    tx.objectStore("sets").getAll(),
    tx.objectStore("programs").getAll(),
    tx.objectStore("programSessions").getAll(),
    tx.objectStore("programSlots").getAll(),
  ]);
  const [activeProgram, target, profile] = await Promise.all([
    tx.objectStore("activeProgram").get("current"),
    tx.objectStore("profile").get("target"),
    tx.objectStore("profile").get("body"),
  ]);
  return {
    queued: await queued,
    lastSync: (await lastSync) ?? null,
    rows: {
      weights,
      measures,
      intake,
      supplements,
      supplementLogs,
      annotations,
      steps,
      activities,
      workouts,
      sets,
      programs,
      programSessions,
      programSlots,
      activeProgram: activeProgram ?? null,
      target: (target as TargetRow | undefined) ?? null,
      profile: (profile as ProfileRow | undefined) ?? null,
    },
  };
}

// A start keeps the name its program session holds on this device at that instant, read in the
// transaction that writes it, so the session done never follows a later rename. Null: the session
// had none (a starting session shows its translated name); a start with no session keeps none.
type Start = Extract<Change, { kind: "workout"; field: "start" }>;
async function withSessionName(tx: WriteTx, start: Start): Promise<Start> {
  if (!start.sessionId) return start;
  const name = (await tx.objectStore("programSessions").get(start.sessionId))?.name ?? null;
  // A stored name always passed the same rule; if one did not, the start still goes through.
  return { ...start, sessionName: isSessionName(name) ? name : null };
}

// One readwrite transaction over every store: all of it is written, or none of it.
async function write(db: AccountDb, body: (tx: WriteTx) => Promise<void>): Promise<void> {
  const tx: WriteTx = db.transaction(ALL, "readwrite");
  const done = tx.done;
  done.catch(() => {}); // the failure below is the one error that propagates
  try {
    await body(tx);
  } catch (error) {
    try {
      tx.abort();
    } catch {
      // already finished or aborted
    }
    throw error;
  }
  await done;
}

export const recordChange = (db: AccountDb, change: Change) => recordChanges(db, [change]);

// A set as ✓ records it: the set, its change in the queue and the open session, in one
// transaction, so a closed app never loses a validated set. A set already at that place of the
// session (another tab validated it) is corrected instead of doubled.
export type SetInput = Omit<Extract<SetChange, { field: "create" }>, "kind" | "field" | "at">;
export async function recordSet(
  db: AccountDb,
  input: SetInput,
  at: string,
  active: ActiveSession,
): Promise<SetChange> {
  let recorded: SetChange | undefined;
  await write(db, async (tx) => {
    const there = (await tx.objectStore("sets").index("workoutId").getAll(input.workoutId)).find(
      (s) => !s.removed && s.slotIndex === input.slotIndex && s.position === input.position,
    );
    const change: SetChange = there
      ? {
          kind: "set",
          id: there.id,
          workoutId: input.workoutId,
          field: "values",
          weightKg: input.weightKg,
          reps: input.reps,
          seconds: input.seconds ?? null,
          rir: input.rir,
          at,
        }
      : { kind: "set", field: "create", ...input, at };
    if (!isValidChange(change)) throw new RangeError("invalid change");
    await applyLocal(tx, change);
    await tx.objectStore("outbox").add({ change });
    await tx.objectStore("activeSession").put(active, "current");
    recorded = change;
  });
  return recorded!;
}

// Starts a session, unless one is open already, here or on another device: then this device
// takes that one up and its id is returned (one open session per account, §9.2; a second tap,
// or React running an effect twice, never opens two).
export async function startWorkout(db: AccountDb, asked: Start): Promise<string> {
  let id = asked.id;
  if (!isValidChange(asked)) throw new RangeError("invalid change");
  await write(db, async (tx) => {
    const workouts = await tx.objectStore("workouts").getAll();
    const sets = await tx.objectStore("sets").getAll();
    const now = new Date();
    const active = await tx.objectStore("activeSession").get("current");
    const open = openWorkout(workouts, { sets, now });
    if (open) {
      id = open.id;
      if (active?.workoutId !== open.id)
        await tx
          .objectStore("activeSession")
          .put({ workoutId: open.id, slotIndex: 0, restEndsAt: null }, "current");
      return;
    }
    // The session left behind is closed in the same go, or nobody would.
    const leaving = forgottenChanges(workouts, sets, now, active);
    for (const change of leaving) {
      await applyLocal(tx, change);
      await tx.objectStore("outbox").add({ change });
    }
    const start = await withSessionName(tx, asked);
    await applyLocal(tx, start);
    await tx.objectStore("outbox").add({ change: start });
    await tx
      .objectStore("activeSession")
      .put({ workoutId: start.id, slotIndex: 0, restEndsAt: null }, "current");
  });
  return id;
}

// What closes the sessions left open. One is ended at its last set. A session without a
// set is removed only when this device holds it: on another device its sets may simply not
// have arrived yet, and a removal outranks them all.
function forgottenChanges(
  workouts: readonly WorkoutRow[],
  sets: readonly SetRow[],
  now: Date,
  active: ActiveSession | undefined | null,
): Change[] {
  const at = now.toISOString();
  return workouts.flatMap((w): Change[] => {
    if (w.endedAt !== null || w.removed) return [];
    const closing = autoClose(w, sets, now);
    if (closing.kind === "end")
      return [{ kind: "workout", id: w.id, field: "ended", value: closing.endedAt, at }];
    if (closing.kind === "remove" && active?.workoutId === w.id)
      return [{ kind: "workout", id: w.id, field: "removed", value: true, at }];
    return [];
  });
}

// When the app opens: closes what a session left open is due (see above), and the device
// forgets it as its open session. Returns whether anything was written.
// Read and written in one transaction: a set recorded meanwhile is either seen or comes after.
export async function closeForgotten(db: AccountDb, now: Date): Promise<boolean> {
  let wrote = false;
  await write(db, async (tx) => {
    const active = ((await tx.objectStore("activeSession").get("current")) ??
      null) as ActiveSession | null;
    const changes = forgottenChanges(
      await tx.objectStore("workouts").getAll(),
      await tx.objectStore("sets").getAll(),
      now,
      active,
    );
    if (changes.length === 0) return;
    const closed = active && changes.some((c) => "id" in c && c.id === active.workoutId);
    await recordInTx(tx, changes, closed ? { active: null } : {});
    wrote = true;
  });
  return wrote;
}

export async function readWeights(db: AccountDb): Promise<Weighing[]> {
  const rows = await db.getAll("weights");
  return rows.flatMap((r) => (r.weightKg === null ? [] : [{ date: r.date, weightKg: r.weightKg }]));
}

export async function readTarget(db: AccountDb): Promise<TargetRange> {
  const row = (await db.get("profile", "target")) as TargetRow | undefined;
  return row ? { minPct: row.minPct, maxPct: row.maxPct } : DEFAULT_TARGET;
}

// The days with at least one measurement.
export async function readMeasures(db: AccountDb): Promise<Measure[]> {
  return (await db.getAll("measures")).flatMap(({ date, waistCm, neckCm, hipCm }) =>
    waistCm === null && neckCm === null && hipCm === null ? [] : [{ date, waistCm, neckCm, hipCm }],
  );
}

// The days with a calorie or protein value.
export async function readIntake(db: AccountDb): Promise<IntakeLog[]> {
  return (await db.getAll("intake")).flatMap(({ date, kcal, proteinG }) =>
    kcal === null && proteinG === null ? [] : [{ date, kcal, proteinG }],
  );
}

export async function readProfile(db: AccountDb): Promise<Profile> {
  const row = (await db.get("profile", "body")) as ProfileRow | undefined;
  return row
    ? { formula: row.formula, birthYear: row.birthYear, heightCm: row.heightCm }
    : EMPTY_PROFILE;
}

// Every supplement, the removed ones too (their ticks still mark creatine courses), oldest first.
export async function readSupplements(db: AccountDb): Promise<SupplementRow[]> {
  return (await db.getAll("supplements")).sort((a, b) => (a.id < b.id ? -1 : 1));
}

// The ticked boxes only.
export async function readSupplementLogs(db: AccountDb): Promise<SupplementLogRow[]> {
  return (await db.getAll("supplementLogs")).filter((l) => l.taken);
}

// The annotations still in place, by day.
export async function readAnnotations(db: AccountDb): Promise<AnnotationRow[]> {
  return (await db.getAll("annotations"))
    .filter((a) => !a.removed)
    .sort((a, b) => (a.date < b.date ? -1 : a.date > b.date ? 1 : 0));
}

// The days with steps.
export async function readSteps(db: AccountDb): Promise<StepsLog[]> {
  return (await db.getAll("steps")).flatMap(({ date, steps }) =>
    steps === null ? [] : [{ date, steps }],
  );
}

// The activities still in place, by day, as the shared rules read them.
export async function readActivities(db: AccountDb): Promise<Activity[]> {
  return (await db.getAll("activities"))
    .filter((a) => !a.removed)
    .map((a): Activity => ({
      id: a.id,
      date: a.date,
      kind: a.type,
      durationMin: a.durationMin,
      cardioType: a.cardioType,
      climbStyle: a.climbStyle,
      climbRuns: a.climbRuns,
      climbGrade: a.climbGrade,
      climbColor: a.climbColor,
      removed: false,
    }))
    .sort((a, b) => (a.date < b.date ? -1 : a.date > b.date ? 1 : a.id < b.id ? -1 : 1));
}

// Every session and set, removed ones included: the shared rules (liveSets) leave those out.
export async function readHistory(db: AccountDb): Promise<History> {
  const [workouts, sets] = await Promise.all([db.getAll("workouts"), db.getAll("sets")]);
  return { workouts, sets };
}

// The programs as the screens read them: what this device holds, the starting rows it lacks
// read from the seed, every time left out.
const recordOf = <T>(row: object) =>
  Object.fromEntries(
    Object.entries(row).filter(([k, v]) => !k.endsWith("At") && !(k === "measure" && v === null)),
  ) as T;
export async function readPrograms(db: AccountDb): Promise<StoredPrograms> {
  const tx = db.transaction(["programs", "programSessions", "programSlots", "activeProgram"]);
  const [programs, sessions, slots, active] = await Promise.all([
    tx.objectStore("programs").getAll(),
    tx.objectStore("programSessions").getAll(),
    tx.objectStore("programSlots").getAll(),
    tx.objectStore("activeProgram").get("current"),
  ]);
  return withSeed({
    ...(active && { activeId: active.programId, activeAt: active.at }),
    programs: programs.map(recordOf<Program>),
    sessions: sessions.map(recordOf<ProgramSession>),
    slots: slots.map(recordOf<ProgramSlot>),
  });
}

export async function readActiveSession(db: AccountDb): Promise<ActiveSession | null> {
  return (await db.get("activeSession", "current")) ?? null;
}

// The session screen's data from one transaction: two reads, settling apart, would show the
// rest started by a set before that set (and a rest label judged on the history before it).
export async function readSessionView(
  db: AccountDb,
): Promise<{ active: ActiveSession | null; history: History }> {
  const tx = db.transaction(["activeSession", "workouts", "sets"]);
  const [active, workouts, sets] = await Promise.all([
    tx.objectStore("activeSession").get("current"),
    tx.objectStore("workouts").getAll(),
    tx.objectStore("sets").getAll(),
  ]);
  return { active: active ?? null, history: { workouts, sets } };
}

export async function readOutbox(db: AccountDb, limit?: number): Promise<OutboxEntry[]> {
  return (await db.getAll("outbox", null, limit)) as OutboxEntry[];
}

export async function readCursor(db: AccountDb): Promise<string> {
  return ((await db.get("meta", "cursor")) as string | undefined) ?? "0";
}

// The thing an entry is about, as a person counts entries: one weigh-in per day however many
// corrections, one box per supplement and day, one profile, one session.
function entryOf(change: Change): string {
  switch (change.kind) {
    case "weight":
    case "measure":
    case "intake":
      return `${change.kind}|${change.date}`;
    case "target":
    case "profile":
      return change.kind;
    case "supplement":
    case "annotation":
    case "activity":
      return `${change.kind}|${change.id}`;
    case "steps":
      return `steps|${change.date}`;
    case "supplementLog":
      return `${change.kind}|${change.supplementId}|${change.date}`;
    case "workout":
      return `workout|${change.id}`;
    case "set":
      return `workout|${change.workoutId}`; // a session is one entry, however many sets
    case "activeProgram":
      return change.kind;
    case "program":
    case "programSession":
    case "programSlot":
      return `${change.kind}|${change.id}`;
  }
}

// What is waiting: the days weighed, and every entry (weigh-ins included).
export async function pendingCounts(db: AccountDb): Promise<{ weighings: number; total: number }> {
  const changes = (await db.getAll("outbox")).map((e) => e.change);
  const entries = new Set(changes.map(entryOf));
  const weighings = [...entries].filter((e) => e.startsWith("weight|")).length;
  return { weighings, total: entries.size };
}

export async function readRejected(db: AccountDb): Promise<RejectedEntry[]> {
  return (await db.getAll("rejected")) as RejectedEntry[];
}

// The person has read about them.
export async function clearRejected(db: AccountDb): Promise<void> {
  await db.clear("rejected");
}

// After a 200: drop exactly the changes that were sent, keep a trace of the refused ones and
// take back what they showed, take the server's rows, then put back on top the changes entered
// while the request was out (unless the server holds a later write), and keep the cursor. One
// transaction, so a closed app never keeps half of it.
export async function applyServer(
  db: AccountDb,
  sent: readonly OutboxEntry[],
  response: SyncResponse,
  now: Date = new Date(),
): Promise<void> {
  const tx: WriteTx = db.transaction(ALL, "readwrite");
  const done = tx.done;
  done.catch(() => {}); // the failure below is the one error that propagates
  try {
    // Each request is guarded as it is made: a row that throws synchronously must not leave the
    // earlier ones unhandled when the abort rejects them all.
    const ops: Promise<unknown>[] = [];
    const queue = (op: Promise<unknown>) => {
      op.catch(() => {});
      ops.push(op);
    };
    for (const { id } of sent) queue(tx.objectStore("outbox").delete(id));
    for (const { index, reason } of response.rejected) {
      const entry = sent[index];
      if (!entry) continue; // an index this request never had: nothing to drop
      queue(tx.objectStore("rejected").add({ change: entry.change, reason }));
      // One after the other: two changes of one row read it, then write it, and must not cross.
      await revert(tx, entry.change);
    }
    await Promise.all(ops);
    for (const row of response.weights) queue(tx.objectStore("weights").put(row));
    for (const row of response.measures) queue(tx.objectStore("measures").put(row));
    for (const row of response.intake) queue(tx.objectStore("intake").put(row));
    for (const row of response.supplements) queue(tx.objectStore("supplements").put(row));
    for (const row of response.supplementLogs) queue(tx.objectStore("supplementLogs").put(row));
    for (const row of response.annotations) queue(tx.objectStore("annotations").put(row));
    for (const row of response.steps) queue(tx.objectStore("steps").put(row));
    for (const row of response.activities) queue(tx.objectStore("activities").put(row));
    for (const row of response.workouts) queue(tx.objectStore("workouts").put(row));
    for (const row of response.sets) queue(tx.objectStore("sets").put(row));
    // Absent from an older server's answer: nothing to take.
    for (const store of ["programs", "programSessions", "programSlots"] as const)
      for (const row of response[store] ?? []) queue(tx.objectStore(store).put(row as never));
    if (response.activeProgram)
      queue(tx.objectStore("activeProgram").put(response.activeProgram, "current"));
    if (response.target) queue(tx.objectStore("profile").put(response.target, "target"));
    if (response.profile) queue(tx.objectStore("profile").put(response.profile, "body"));
    await Promise.all(ops);
    // A slot change merges as on the server: one written for another measure than the server's
    // row stays out, as the server will refuse it.
    const batch: BatchTimes = new Set();
    for (const { change } of await tx.objectStore("outbox").getAll())
      if (change.kind === "programSlot") await applyProgram(tx, change, batch);
      else if (isNewer(change.at, await localAt(tx, change))) await applyLocal(tx, change);
    // The open session was finished or removed on another device: this one lets it go.
    const active = await tx.objectStore("activeSession").get("current");
    const session = active && (await tx.objectStore("workouts").get(active.workoutId));
    if (active && (!session || session.endedAt !== null || session.removed))
      await tx.objectStore("activeSession").delete("current");
    await tx.objectStore("meta").put(response.cursor, "cursor");
    // Nothing more to pull and nothing left to send: the store holds what the server holds, as of
    // now. The export says how fresh it is from this.
    if (!response.hasMore && (await tx.objectStore("outbox").count()) === 0)
      await tx.objectStore("meta").put(now.toISOString(), "lastSync");
  } catch (error) {
    try {
      tx.abort(); // nothing of a half-applied answer stays
    } catch {
      // already finished or aborted
    }
    throw error;
  }
  await done;
}

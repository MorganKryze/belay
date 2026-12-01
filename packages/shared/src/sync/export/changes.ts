import { isCreatineName } from "../../body/supplements";
import { isEffort } from "../../training/workout";
import { isNewer } from "../merge";
import type {
  ActiveProgramRow,
  ActivityRow,
  AnnotationRow,
  Change,
  IntakeRow,
  MeasureRow,
  ProfileRow,
  ProgramRow,
  ProgramSessionRow,
  ProgramSlotRow,
  SetRow,
  StepsRow,
  SupplementLogRow,
  SupplementRow,
  TargetRow,
  WeightRow,
  WorkoutRow,
} from "../schema";

// Every record a device holds, in the sync contract's row shapes, tombstones included.
export type ExportRows = {
  weights: WeightRow[];
  measures: MeasureRow[];
  intake: IntakeRow[];
  supplements: SupplementRow[];
  supplementLogs: SupplementLogRow[];
  annotations: AnnotationRow[];
  steps: StepsRow[];
  activities: ActivityRow[];
  workouts: WorkoutRow[];
  sets: SetRow[];
  programs: ProgramRow[];
  programSessions: ProgramSessionRow[];
  programSlots: ProgramSlotRow[];
  activeProgram: ActiveProgramRow | null;
  target: TargetRow | null;
  profile: ProfileRow | null;
};

// A file from before the effort was a field of the session: its `efforts` list, read only.
export type LegacyEfforts = { efforts?: { workoutId: string; floor: number | null }[] };

// The effort a file from before the session row carried its effort gives: each floor of a session in the file, ended, whose row
// holds no effort time of its own, dated at the session's end. A row's own effort is never
// replaced, an open session has no end to date by, and no floor, or one outside the floors, is no effort.
// A session is named in any case, and of two rows holding it, the last is read.
export function legacyEffortChanges(rows: ExportRows & LegacyEfforts): Change[] {
  const byId = new Map(rows.workouts.map((w) => [w.id.toLowerCase(), w]));
  const out: Change[] = [];
  for (const e of rows.efforts ?? []) {
    const w = byId.get(e.workoutId.toLowerCase());
    if (!isEffort(e.floor) || !w || w.endedAt === null || (w.effortAt ?? null) !== null) continue;
    out.push({ kind: "workout", id: w.id, field: "effort", value: e.floor, at: w.endedAt });
  }
  return out;
}

// The changes that rebuild these rows through the one merge: each written field with its own
// time, each creation once, parents before children. A program's, a program session's or a
// slot's creation carries no time of its own in a row: it takes `exportedAt`, never compared,
// since the merge writes a creation only where the row is absent. A session's start takes its
// start.
export function changesFromRows(rows: ExportRows & LegacyEfforts, exportedAt: string): Change[] {
  const out: Change[] = [];
  const field = <T>(at: string | null, make: (at: string) => T) => {
    if (at !== null) out.push(make(at) as Change);
  };

  for (const r of rows.weights)
    out.push({ kind: "weight", date: r.date, weightKg: r.weightKg, at: r.at });
  for (const r of rows.measures) {
    field(r.waistAt, (at) => ({
      kind: "measure",
      date: r.date,
      field: "waist",
      value: r.waistCm,
      at,
    }));
    field(r.neckAt, (at) => ({
      kind: "measure",
      date: r.date,
      field: "neck",
      value: r.neckCm,
      at,
    }));
    field(r.hipAt, (at) => ({ kind: "measure", date: r.date, field: "hip", value: r.hipCm, at }));
  }
  for (const r of rows.intake) {
    field(r.kcalAt, (at) => ({ kind: "intake", date: r.date, field: "kcal", value: r.kcal, at }));
    field(r.proteinAt, (at) => ({
      kind: "intake",
      date: r.date,
      field: "protein",
      value: r.proteinG,
      at,
    }));
  }
  if (rows.target)
    field(rows.target.at, (at) => ({
      kind: "target",
      minPct: rows.target!.minPct,
      maxPct: rows.target!.maxPct,
      at,
    }));
  if (rows.profile) {
    const p = rows.profile;
    field(p.formulaAt, (at) => ({ kind: "profile", field: "formula", value: p.formula, at }));
    field(p.birthYearAt, (at) => ({ kind: "profile", field: "birthYear", value: p.birthYear, at }));
    field(p.heightAt, (at) => ({ kind: "profile", field: "height", value: p.heightCm, at }));
  }
  for (const r of rows.supplements) {
    // The kind travels only where the name would decide otherwise.
    const creatine = r.kind === "creatine";
    out.push({
      kind: "supplement",
      id: r.id,
      field: "name",
      value: r.name,
      ...(creatine !== isCreatineName(r.name) && { creatine }),
      at: r.nameAt,
    });
    field(r.removedAt, (at) => ({
      kind: "supplement",
      id: r.id,
      field: "removed",
      value: r.removed,
      at,
    }));
  }
  for (const r of rows.supplementLogs)
    out.push({
      kind: "supplementLog",
      supplementId: r.supplementId,
      date: r.date,
      taken: r.taken,
      at: r.at,
    });
  for (const r of rows.annotations) {
    out.push({
      kind: "annotation",
      id: r.id,
      field: "fields",
      date: r.date,
      type: r.type,
      label: r.label,
      at: r.fieldsAt,
    });
    field(r.removedAt, (at) => ({
      kind: "annotation",
      id: r.id,
      field: "removed",
      value: r.removed,
      at,
    }));
  }
  for (const r of rows.steps)
    field(r.stepsAt, (at) => ({ kind: "steps", date: r.date, value: r.steps, at }));
  for (const r of rows.activities) {
    out.push({
      kind: "activity",
      id: r.id,
      field: "fields",
      date: r.date,
      type: r.type,
      durationMin: r.durationMin,
      cardioType: r.cardioType,
      climbStyle: r.climbStyle,
      climbRuns: r.climbRuns,
      climbGrade: r.climbGrade,
      climbColor: r.climbColor,
      at: r.fieldsAt,
    });
    field(r.removedAt, (at) => ({
      kind: "activity",
      id: r.id,
      field: "removed",
      value: r.removed,
      at,
    }));
  }

  // Programs before their sessions, sessions before their slots and the sessions done.
  for (const r of rows.programs) {
    out.push({
      kind: "program",
      id: r.id,
      field: "create",
      name: r.name,
      schedule: r.schedule,
      at: exportedAt,
    });
    field(r.nameAt, (at) => ({ kind: "program", id: r.id, field: "name", value: r.name, at }));
    field(r.scheduleAt, (at) => ({
      kind: "program",
      id: r.id,
      field: "schedule",
      value: r.schedule,
      at,
    }));
    field(r.removedAt, (at) => ({
      kind: "program",
      id: r.id,
      field: "removed",
      value: r.removed,
      at,
    }));
  }
  if (rows.activeProgram)
    field(rows.activeProgram.at, (at) => ({
      kind: "activeProgram",
      programId: rows.activeProgram!.programId,
      at,
    }));
  for (const r of rows.programSessions) {
    out.push({
      kind: "programSession",
      id: r.id,
      field: "create",
      name: r.name,
      programId: r.programId,
      position: r.position,
      at: exportedAt,
    });
    field(r.nameAt, (at) => ({
      kind: "programSession",
      id: r.id,
      field: "name",
      value: r.name,
      at,
    }));
    field(r.placeAt, (at) => ({
      kind: "programSession",
      id: r.id,
      field: "place",
      programId: r.programId,
      position: r.position,
      at,
    }));
    field(r.removedAt, (at) => ({
      kind: "programSession",
      id: r.id,
      field: "removed",
      value: r.removed,
      at,
    }));
  }
  for (const r of rows.programSlots) {
    const measure = r.measure;
    out.push({
      kind: "programSlot",
      id: r.id,
      field: "create",
      sessionId: r.sessionId,
      position: r.position,
      rule: r.rule,
      exerciseId: r.exerciseId,
      ...(measure === "seconds" && { measure }),
      sets: r.sets,
      repRange: r.repRange,
      rirTarget: r.rirTarget,
      restSec: r.restSec,
      warmupSets: r.warmupSets as never,
      isMain: r.isMain,
      groupKey: r.groupKey,
      at: exportedAt,
    } as Change);
    const slot = (name: string, at: string | null, rest: object) =>
      field(at, (a) => ({ kind: "programSlot", id: r.id, field: name, ...rest, at: a }));
    slot("position", r.positionAt, { value: r.position });
    slot("exercise", r.exerciseAt, {
      exerciseId: r.exerciseId,
      measure,
      repRange: r.repRange,
      warmupSets: r.warmupSets,
    });
    slot("reps", r.repsAt, { value: r.repRange, measure });
    slot("sets", r.setsAt, { value: r.sets });
    slot("rir", r.rirAt, { value: r.rirTarget });
    slot("rest", r.restAt, { value: r.restSec });
    slot("warmups", r.warmupsAt, { value: r.warmupSets, measure });
    slot("main", r.mainAt, { value: r.isMain });
    slot("group", r.groupAt, { value: r.groupKey });
    slot("rule", r.ruleAt, { value: r.rule });
    slot("removed", r.removedAt, { value: r.removed });
  }

  for (const r of rows.workouts) {
    out.push({
      kind: "workout",
      id: r.id,
      field: "start",
      sessionCode: r.sessionCode,
      ...(r.sessionId !== undefined && { sessionId: r.sessionId }),
      ...(r.sessionName !== undefined && { sessionName: r.sessionName }),
      plan: r.plan,
      startedAt: r.startedAt,
      at: r.startedAt,
    });
    field(r.planAt, (at) => ({ kind: "workout", id: r.id, field: "plan", value: r.plan, at }));
    field(r.startedAtAt, (at) => ({
      kind: "workout",
      id: r.id,
      field: "startedAt",
      value: r.startedAt,
      at,
    }));
    field(r.endedAtAt, (at) => ({
      kind: "workout",
      id: r.id,
      field: "ended",
      value: r.endedAt,
      at,
    }));
    field(r.noteAt, (at) => ({ kind: "workout", id: r.id, field: "note", value: r.note, at }));
    field(r.effortAt ?? null, (at) => ({
      kind: "workout",
      id: r.id,
      field: "effort",
      value: r.effort ?? null,
      at,
    }));
    field(r.exerciseNotesAt, (at) => ({
      kind: "workout",
      id: r.id,
      field: "exerciseNotes",
      value: r.exerciseNotes,
      at,
    }));
    field(r.removedAt, (at) => ({
      kind: "workout",
      id: r.id,
      field: "removed",
      value: r.removed,
      at,
    }));
  }
  out.push(...legacyEffortChanges(rows));
  for (const r of rows.sets) {
    out.push({
      kind: "set",
      id: r.id,
      workoutId: r.workoutId,
      field: "create",
      slotIndex: r.slotIndex,
      position: r.position,
      exerciseId: r.exerciseId,
      warmup: r.warmup,
      weightKg: r.weightKg,
      reps: r.reps,
      seconds: r.seconds,
      rir: r.rir,
      doneAt: r.doneAt,
      at: r.fieldsAt,
    });
    // A creation is written once: where the set exists, its values come by their own change
    // (on an empty store it ties with the creation, and what is stored stays).
    out.push({
      kind: "set",
      id: r.id,
      workoutId: r.workoutId,
      field: "values",
      weightKg: r.weightKg,
      reps: r.reps,
      seconds: r.seconds,
      rir: r.rir,
      at: r.fieldsAt,
    });
    field(r.removedAt, (at) => ({
      kind: "set",
      id: r.id,
      workoutId: r.workoutId,
      field: "removed",
      value: r.removed,
      at,
    }));
  }
  // A time later than the file itself comes from a clock ahead: kept as is, it would win over
  // every edit made after the import, and a second import would write it again.
  return out.map((c) => (c.at > exportedAt ? { ...c, at: exportedAt } : c));
}

// The key of a row in its kind: its id, or its day, or the supplement and its day.
const keyOf = (kind: string, row: Record<string, unknown>): string =>
  kind === "supplementLogs"
    ? `${row.supplementId as string}/${row.date as string}`
    : ((row.id ?? row.date ?? "") as string);
// A field's write time is no value of its own (a session's start and end, a set's time are).
const isTime = (field: string) =>
  field === "at" || (field.endsWith("At") && !["startedAt", "endedAt", "doneAt"].includes(field));
// The time a value was written under, where its name does not say it.
const TIME_OF: Record<string, string> = {
  waistCm: "waistAt",
  neckCm: "neckAt",
  hipCm: "hipAt",
  proteinG: "proteinAt",
  heightCm: "heightAt",
  kind: "nameAt",
  programId: "placeAt",
  exerciseId: "exerciseAt",
  measure: "exerciseAt",
  repRange: "repsAt",
  sets: "setsAt",
  rirTarget: "rirAt",
  restSec: "restAt",
  warmupSets: "warmupsAt",
  isMain: "mainAt",
  groupKey: "groupAt",
};
// The key holding a field's write time in its row, or none (a creation's own field).
function timeKey(row: Record<string, unknown>, field: string): string | undefined {
  return [
    `${field}At`,
    TIME_OF[field],
    field === "position" ? "placeAt" : undefined,
    "fieldsAt",
    "at",
  ].find((k): k is string => k !== undefined && k in row);
}
// One form per value: keys sorted, absent read as null.
function canonical(v: unknown): string {
  return JSON.stringify(v ?? null, (_, x: unknown) =>
    x && typeof x === "object" && !Array.isArray(x)
      ? Object.fromEntries(Object.entries(x).toSorted(([a], [b]) => (a < b ? -1 : 1)))
      : x,
  );
}

export type Overlap = { kind: keyof ExportRows; key: string; field: string };

// The values both sides hold with other contents, written in the file: an import keeps the later
// of each.
export function overlapCount(
  here: ExportRows,
  incoming: ExportRows,
): { count: number; values: Overlap[] } {
  const values: Overlap[] = [];
  for (const kind of Object.keys(here) as (keyof ExportRows)[]) {
    const list = (rows: ExportRows) => {
      const v: unknown = rows[kind];
      return (Array.isArray(v) ? v : v ? [v] : []) as Record<string, unknown>[];
    };
    const ours = new Map(list(here).map((r) => [keyOf(kind, r), r]));
    for (const theirs of list(incoming)) {
      const key = keyOf(kind, theirs);
      const mine = ours.get(key);
      if (!mine) continue;
      for (const field of new Set([...Object.keys(mine), ...Object.keys(theirs)])) {
        if (isTime(field)) continue;
        // A time the file holds as null, or lacks while this side has one, means the file never
        // wrote the value: a row from before the field existed.
        const time = timeKey(theirs, field) ?? timeKey(mine, field);
        if (time !== undefined && (theirs[time] ?? null) === null) continue;
        if (canonical(mine[field]) !== canonical(theirs[field])) values.push({ kind, key, field });
      }
    }
  }
  return { count: values.length, values };
}

// Each value both sides hold with other contents, and the one the sync's merge keeps: the later
// write as `isNewer` reads it, the side already there on a tie (nothing older overwrites newer).
// `exportedAt`: the incoming side's times are brought back to it, as `changesFromRows` does.
// `hereAt`, `incomingAt`: when each side's value was written, when its row says so.
export type SidedOverlap = Overlap & {
  kept: "here" | "incoming";
  hereAt: string | null;
  incomingAt: string | null;
};
export function sidedOverlaps(
  here: ExportRows,
  incoming: ExportRows,
  exportedAt?: string,
): SidedOverlap[] {
  const row = (rows: ExportRows, { kind, key }: Overlap) => {
    const v: unknown = rows[kind];
    const list = (Array.isArray(v) ? v : v ? [v] : []) as Record<string, unknown>[];
    return list.find((r) => keyOf(kind, r) === key) ?? {};
  };
  return overlapCount(here, incoming).values.map((o) => {
    const [mine, theirs] = [row(here, o), row(incoming, o)];
    const time = timeKey(theirs, o.field) ?? timeKey(mine, o.field);
    const at = (r: Record<string, unknown>) => (time ? ((r[time] as string | null) ?? null) : null);
    const raw = at(theirs);
    const coming = raw !== null && exportedAt !== undefined && raw > exportedAt ? exportedAt : raw;
    const wins = coming !== null && isNewer(coming, at(mine));
    return { ...o, kept: wins ? "incoming" : "here", hereAt: at(mine), incomingAt: raw };
  });
}

export type Counts = Record<
  | "sessions"
  | "sets"
  | "activities"
  | "weighIns"
  | "measures"
  | "intake"
  | "steps"
  | "supplements"
  | "programs",
  number
>;

// What a file holds, as a person counts it: tombstones left out.
export function countsOf(rows: ExportRows): Counts {
  const kept = (list: { removed: boolean }[]) => list.filter((r) => !r.removed).length;
  // A removed session takes its sets with it.
  const gone = new Set(rows.workouts.filter((w) => w.removed).map((w) => w.id));
  return {
    sessions: kept(rows.workouts),
    sets: rows.sets.filter((r) => !r.removed && !gone.has(r.workoutId)).length,
    activities: kept(rows.activities),
    weighIns: rows.weights.filter((r) => r.weightKg !== null).length,
    measures: rows.measures.filter((r) => [r.waistCm, r.neckCm, r.hipCm].some((v) => v !== null))
      .length,
    intake: rows.intake.filter((r) => r.kcal !== null || r.proteinG !== null).length,
    steps: rows.steps.filter((r) => r.steps !== null).length,
    supplements: kept(rows.supplements),
    programs: kept(rows.programs),
  };
}

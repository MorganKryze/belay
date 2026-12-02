// Which sessions and weigh-ins Health should hold, from the phone's own data: Belay's rules for
// Apple Health, kept here so the native side only carries them out. No clock, no storage.
import { toISODate } from "@belay/shared/body/dates";
import type { SetRow, WeightRow, WorkoutRow } from "@belay/shared/sync/schema";
import type { HealthObject, HealthOutcome, HealthSettings, Written } from "./health";

export const sessionKey = (id: string): string => `belay-session-${id}`;
export const weighingKey = (date: string): string => `belay-weighing-${date}`;
// Health keeps one store for every app on the phone, and a weigh-in's sync identifier is its day:
// two accounts with Health on would replace and delete each other's samples. The identifier also
// carries this tag of the account's id, which the server gives: the same account reached at
// another address of its server, or from a second device, keeps its tag. FNV-1a on 32 bits: a
// clash between the few accounts of one phone is a one in four billion chance, and the tag stays
// the same across launches.
export function ownerOf(userId: string): string {
  let hash = 0x811c9dc5;
  for (let i = 0; i < userId.length; i++) {
    hash ^= userId.charCodeAt(i);
    hash = Math.imul(hash, 0x01000193);
  }
  return (hash >>> 0).toString(16).padStart(8, "0");
}
// A weigh-in another account wrote, which an attach moved into this one's record: its key names
// that account's owner, so the run removes that sample before it writes the day under its own.
export const movedWeighingKey = (owner: string, date: string): string =>
  `belay-weighing-${owner}-${date}`;
export function movedWeighing(key: string): { owner: string; date: string } | null {
  const m = /^belay-weighing-([0-9a-f]{8})-(\d{4}-\d{2}-\d{2})$/.exec(key);
  return m ? { owner: m[1]!, date: m[2]! } : null;
}
// The record is the account database's own, so its keys need no owner.
export const keyOf = (o: HealthObject): string =>
  o.kind === "workout" || o.kind === "workoutRemoved" ? sessionKey(o.id) : weighingKey(o.date);

export type HealthPlanInput = {
  workouts: readonly WorkoutRow[];
  sets: readonly SetRow[];
  weights: readonly WeightRow[]; // a null weight is a deleted day
  settings: HealthSettings;
  written: Readonly<Record<string, Written>>;
  allowed: { workouts: boolean; weighings: boolean };
  now: number;
  owner: string; // ownerOf the account's id
};

const ms = (iso: string | null) => (iso === null ? -Infinity : Date.parse(iso));

// A session Health can hold: ended, still there, at least one set still there, and ending after
// it starts (a workout needs a span). Null for one in progress, removed or empty.
export function finishedSpan(
  w: WorkoutRow,
  liveSets: number,
): { startedAt: number; endedAt: number } | null {
  if (w.endedAt === null || w.removed || liveSets === 0) return null;
  const startedAt = Date.parse(w.startedAt);
  const endedAt = Date.parse(w.endedAt);
  return endedAt > startedAt ? { startedAt, endedAt } : null;
}

// What the native side takes, as it checks it: a batch with one object outside these bounds is
// refused whole, so such an object is never sent. Times from 1899-12-31 in UTC (08:00 on
// 1900-01-01, the earliest day Belay keeps, east of UTC) to a day past the phone's clock, a
// workout of a day at most, a weigh-in of 20 to 400 kg. Exported for the tests that hold the
// native decoders to the same bounds.
export const EARLIEST = Date.UTC(1899, 11, 31);
export const DAY = 86_400_000;
export const HEALTH_KG_MIN = 20;
export const HEALTH_KG_MAX = 400;
const isTime = (t: number, now: number) => t >= EARLIEST && t <= now + DAY;
const healthTakesSpan = (s: { startedAt: number; endedAt: number }, now: number) =>
  isTime(s.startedAt, now) && isTime(s.endedAt, now) && s.endedAt - s.startedAt <= DAY;
const healthTakesKg = (kg: number) => kg >= HEALTH_KG_MIN && kg <= HEALTH_KG_MAX;

// The import stamps a weigh-in at the start of its day, and each earlier reading that replaces it
// moves that stamp on by 1 ms (health-import.ts). Such a day is already in Health as the scale's
// own sample, whichever device or app imported it; once the person changes it, its time moves off
// the stamp and it goes to Health like a typed one. A second holds far more replacements than a
// day has readings, and nobody types a weigh-in in the first second of a day.
export const IMPORT_STAMP_MS = 1000;
export function isImportStamp(r: WeightRow): boolean {
  const [y, m, d] = r.date.split("-").map(Number) as [number, number, number];
  const offset = Date.parse(r.at) - new Date(y, m - 1, d).getTime();
  return offset >= 0 && offset < IMPORT_STAMP_MS;
}

// Always above the last version this phone wrote, even with a clock set back; otherwise the
// latest time written on the row, which every device derives alike from the merged data.
export const versionOf = (latest: number, last: number | undefined): number =>
  Math.max(Math.floor(latest), (last ?? 0) + 1);

// A weigh-in has a day and no time: 08:00 local on that day, or now when that is earlier, so no
// sample is ever in the future.
export function sampleTime(date: string, now: number): number {
  const [y, m, d] = date.split("-").map(Number) as [number, number, number];
  return Math.min(new Date(y, m - 1, d, 8).getTime(), now);
}

// What Health is asked to do, in the order the rows come: every write and removal that would
// bring it in line with the phone's data, the types it refuses left out.
export function planHealth(input: HealthPlanInput): HealthObject[] {
  const { settings, written, allowed, owner } = input;
  if (!settings.on) return [];
  const everything = settings.history !== "no";
  const from = settings.turnedOnAt ?? Infinity;
  const fromDay = settings.turnedOnAt === null ? "9999-12-31" : toISODate(new Date(from));
  const objects: HealthObject[] = [];

  if (allowed.workouts) {
    const live = new Map<string, number>();
    for (const s of input.sets)
      if (!s.removed) live.set(s.workoutId, (live.get(s.workoutId) ?? 0) + 1);
    for (const w of input.workouts) {
      const key = sessionKey(w.id);
      const kept = written[key];
      const finished = finishedSpan(w, live.get(w.id) ?? 0);
      // Ahead of the phone's clock, most likely a clock set back: it waits for the clock, and the
      // one Health holds stays as it is.
      if (finished && finished.endedAt > input.now + DAY) continue;
      // One Health would refuse is no session for it: left out, or removed if it was written.
      const span = finished && healthTakesSpan(finished, input.now) ? finished : null;
      if (span) {
        // Eligible: new since the setting went on, everything after the history action, and
        // always what this phone already wrote, so its edits follow.
        if (!everything && span.endedAt < from && !kept) continue;
        if (
          (kept?.state === "workout" || kept?.state === "skipped") &&
          kept.startedAt === span.startedAt &&
          kept.endedAt === span.endedAt
        )
          continue;
        const latest = Math.max(
          ...[w.startedAt, w.startedAtAt, w.endedAt, w.endedAtAt, w.removedAt].map(ms),
        );
        objects.push({
          kind: "workout",
          id: w.id,
          ...span,
          version: versionOf(latest, kept?.version),
        });
      } else if (kept?.state === "workout") {
        objects.push({ kind: "workoutRemoved", id: w.id });
      }
    }
  }

  if (allowed.weighings) {
    for (const r of input.weights) {
      if (isImportStamp(r)) continue;
      const key = weighingKey(r.date);
      const kept = written[key];
      const at = sampleTime(r.date, input.now);
      if (r.weightKg !== null && healthTakesKg(r.weightKg) && isTime(at, input.now)) {
        if (!everything && r.date < fromDay && !kept) continue;
        if (kept?.state === "weighing" && kept.kg === r.weightKg) continue;
        objects.push({
          kind: "weighing",
          owner,
          date: r.date,
          kg: r.weightKg,
          at,
          version: versionOf(Date.parse(r.at), kept?.version),
        });
      } else if (kept?.state === "weighing") {
        objects.push({ kind: "weighingRemoved", owner, date: r.date });
      }
    }
  }
  return objects;
}

// What the record keeps once Health answered; null leaves the object pending for the next run.
export function afterOutcome(
  o: HealthObject,
  outcome: HealthOutcome,
  kept: Written | undefined,
): Written | null {
  const version = kept?.version ?? 0;
  switch (outcome) {
    case "written":
      if (o.kind === "workout")
        return { state: "workout", version: o.version, startedAt: o.startedAt, endedAt: o.endedAt };
      if (o.kind === "weighing") return { state: "weighing", version: o.version, kg: o.kg };
      return null;
    case "removed":
      return { state: "removed", version };
    case "overlap":
      return o.kind === "workout"
        ? { state: "skipped", version, startedAt: o.startedAt, endedAt: o.endedAt }
        : null;
    default:
      return null;
  }
}

// What « Envoyer l’historique » would add: the finished sessions and weigh-ins from before the
// setting went on that this phone has not written.
export function historyCounts(
  input: Pick<HealthPlanInput, "workouts" | "sets" | "weights" | "settings" | "written">,
): { sessions: number; weighings: number } {
  const plan = planHealth({
    ...input,
    settings: { ...input.settings, on: true, history: "asked" },
    allowed: { workouts: true, weighings: true },
    // A sample's time does not count here, and the phone records nothing ahead of its clock.
    now: Infinity,
    owner: "", // nor does whose it is: the record's keys carry none
  });
  const from = input.settings.turnedOnAt ?? Infinity;
  const fromDay = input.settings.turnedOnAt === null ? "9999-12-31" : toISODate(new Date(from));
  return {
    sessions: plan.filter(
      (o) => o.kind === "workout" && o.endedAt < from && !input.written[keyOf(o)],
    ).length,
    weighings: plan.filter(
      (o) => o.kind === "weighing" && o.date < fromDay && !input.written[keyOf(o)],
    ).length,
  };
}

// What an asked history still has to write from before the setting went on, whatever this phone
// recorded for it: a day handed back after an attach, or a value edited since it was written,
// counts as much as one never written. Days another account's sample still holds wait for its
// removal and are not this history's. Both types count, whatever Health allows now.
export function historyBefore(
  input: Pick<HealthPlanInput, "workouts" | "sets" | "weights" | "settings" | "written" | "now">,
  heldElsewhere: ReadonlySet<string>,
): { sessions: number; weighings: number } {
  const plan = planHealth({
    ...input,
    settings: { ...input.settings, on: true, history: "asked" },
    allowed: { workouts: true, weighings: true },
    owner: "",
  });
  const from = input.settings.turnedOnAt ?? Infinity;
  const fromDay = input.settings.turnedOnAt === null ? "9999-12-31" : toISODate(new Date(from));
  return {
    sessions: plan.filter((o) => o.kind === "workout" && o.endedAt < from).length,
    weighings: plan.filter(
      (o) => o.kind === "weighing" && o.date < fromDay && !heldElsewhere.has(o.date),
    ).length,
  };
}

// An asked history is sent once nothing of it is left behind: every type still holding rows from
// before the setting went on that this phone never wrote was allowed at the run.
export function historyComplete(
  counts: { sessions: number; weighings: number },
  allowed: { workouts: boolean; weighings: boolean },
): boolean {
  return (
    (counts.sessions === 0 || allowed.workouts) && (counts.weighings === 0 || allowed.weighings)
  );
}

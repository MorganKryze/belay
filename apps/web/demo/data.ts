// The demo account: ten weeks of invented training, weigh-ins and steps, for the README's
// pictures. No real person is behind any of it: the figures are made up to read as a plausible
// cut with steady progress, and every id is a placeholder.
import type { Change } from "@belay/shared/sync/schema";
import { sessionByCode, starterProgram } from "@belay/shared/training/program";

// Wednesday 7 October 2026, 6 p.m. in Paris, the clock the e2e suite stands on too.
export const NOW = new Date("2026-10-07T18:00:00+02:00");
export const TODAY = "2026-10-07";
// The name the app greets: plainly not a person.
export const DEMO_PERSON = { id: "0199c3a2-7b1e-7cc0-8f3e-0000000de300", displayName: "Demo" };

const DAY = 86_400_000;
const isoDay = (d: Date) => d.toISOString().slice(0, 10);
const addDays = (day: string, n: number) =>
  isoDay(new Date(Date.parse(`${day}T12:00:00Z`) + n * DAY));
const weekday = (day: string) => new Date(`${day}T12:00:00Z`).getUTCDay(); // 0 = Sunday

// Ids in the UUID v7 shape, numbered: the server checks the shape, never the meaning.
let next = 0;
const uuid = () => `0199c3a2-7b1e-7cc0-8f3e-${(++next).toString(16).padStart(12, "0")}`;
// The same noise on every run, so two captures draw the same chart.
const noise = (n: number) => Math.sin(n * 12.9898) * 0.5 + Math.sin(n * 4.1414) * 0.3;
const round = (x: number, step: number) => Math.round(x / step) * step;

const FIRST_WEIGH_IN = "2026-07-27";
const FIRST_SESSION = "2026-08-10";

// A cut of about 0.6 % a week: 84.8 kg ten weeks ago, about 80.5 kg today, with the daily swing
// of water and salt on top. One morning in seven goes unweighed.
export function weighIns({ today = true } = {}) {
  const rows: { date: string; weightKg: number }[] = [];
  for (let n = 0, day = FIRST_WEIGH_IN; day <= TODAY; n++, day = addDays(day, 1)) {
    if (n % 7 === 4) continue;
    if (day === TODAY && !today) continue;
    rows.push({ date: day, weightKg: round(84.8 - 0.06 * n + noise(n) * 0.6, 0.1) });
  }
  return rows;
}

// Where each lift starts and how much it gains a week, in kilograms.
const LOADS: Record<string, [start: number, perWeek: number]> = {
  "ds:0025": [70, 1.25], // bench press
  "ds:0405": [18, 0.5],
  "ds:0739": [120, 5],
  "ds:0334": [8, 0.25],
  "ds:0201": [25, 1.25],
  "ds:0605": [60, 2.5],
  "ds:0043": [90, 2.5], // squat
  "ds:0085": [80, 2.5],
  "ds:0410": [16, 0.5],
  "ds:0586": [40, 1.25],
  "ds:0314": [24, 0.5],
  "ds:0175": [30, 1.25],
  "ds:0594": [40, 1.25],
  "belay:barbell-hip-thrust": [100, 5],
  "ds:0327": [26, 0.5],
  "ds:0585": [45, 1.25],
  "ds:0662": [0, 0], // push-up, body weight
  "belay:cable-face-pull": [20, 0.5],
  "ds:0385": [6, 0],
  "ds:0872": [0, 0],
};

function session(code: string, day: string, week: number, { open = false } = {}): Change[] {
  const id = uuid();
  const plan = [...sessionByCode(code, starterProgram)!.slots];
  const startedAt = new Date(`${day}T${open ? "17:40" : "18:05"}:00+02:00`).toISOString();
  const changes: Change[] = [
    { kind: "workout", id, field: "start", sessionCode: code, plan, startedAt, at: startedAt },
  ];
  let minute = 0;
  plan.forEach((slot, slotIndex) => {
    // An open session stops after its first lift's second work set.
    if (open && slotIndex > 0) return;
    const [start, gain] = LOADS[slot.exerciseId] ?? [20, 0];
    const kg = round(
      start + gain * week,
      slot.exerciseId.startsWith("ds:0") && start < 30 ? 0.5 : 1.25,
    );
    const [low, high] = slot.repRange;
    // On the gym floor the warm-ups come first, ticked off one by one.
    if (open)
      [0.4, 0.6, 0.8].slice(0, slot.warmupSets).forEach((share, k) => {
        minute += 2;
        const doneAt = new Date(Date.parse(startedAt) + minute * 60_000).toISOString();
        changes.push({
          kind: "set",
          id: uuid(),
          workoutId: id,
          field: "create",
          slotIndex,
          position: k,
          exerciseId: slot.exerciseId,
          warmup: true,
          weightKg: round(kg * share, 5),
          reps: [5, 3, 1][k]!,
          seconds: null,
          rir: null,
          doneAt,
          at: doneAt,
        });
      });
    for (let k = 0; k < (open ? 2 : slot.sets); k++) {
      minute += 3;
      const doneAt = new Date(Date.parse(startedAt) + minute * 60_000).toISOString();
      changes.push({
        kind: "set",
        id: uuid(),
        workoutId: id,
        field: "create",
        slotIndex,
        // Positions count from 0, the warm-ups first.
        position: slot.warmupSets + k,
        exerciseId: slot.exerciseId,
        warmup: false,
        weightKg: kg,
        reps: Math.max(low, high - k - (week % 2)),
        seconds: null,
        rir: k === slot.sets - 1 ? 1 : 2,
        doneAt,
        at: doneAt,
      });
    }
  });
  if (!open) {
    const endedAt = new Date(Date.parse(startedAt) + (minute + 6) * 60_000).toISOString();
    changes.push({ kind: "workout", id, field: "ended", value: endedAt, at: endedAt });
  }
  return changes;
}

// Three sessions a week, Monday, Wednesday and Friday, in the program's turn (A, B, C), a
// bouldering evening on Saturdays, a run on some Sundays, steps every day and the waist every
// Monday. `running` leaves today's session open at its first lift, as on the gym floor.
export function demoChanges({ running = false } = {}): Change[] {
  next = 0;
  const changes: Change[] = [];
  let turn = 0;
  for (let n = 0, day = FIRST_SESSION; day <= TODAY; n++, day = addDays(day, 1)) {
    const at = new Date(`${day}T20:00:00+02:00`).toISOString();
    const week = Math.floor(n / 7);
    const dow = weekday(day);
    if (dow === 1 || dow === 3 || dow === 5) {
      const code = ["A", "B", "C"][turn % 3]!;
      if (day < TODAY) {
        changes.push(...session(code, day, week));
        turn++;
      } else if (running) changes.push(...session(code, day, week, { open: true }));
    }
    if (dow === 6)
      changes.push({
        kind: "activity",
        id: uuid(),
        field: "fields",
        date: day,
        type: "climbing",
        durationMin: 90 + (week % 3) * 15,
        cardioType: null,
        climbStyle: "boulder",
        climbRuns: 12 + (week % 4),
        climbGrade: week > 5 ? "6b+" : "6b",
        climbColor: null,
        at,
      });
    if (dow === 0 && week % 2 === 0)
      changes.push({
        kind: "activity",
        id: uuid(),
        field: "fields",
        date: day,
        type: "cardio",
        durationMin: 35,
        cardioType: "run",
        climbStyle: null,
        climbRuns: null,
        climbGrade: null,
        climbColor: null,
        at,
      });
    changes.push({
      kind: "steps",
      date: day,
      value: Math.round(8500 + noise(n + 3) * 3500),
      at,
    });
    if (dow === 1)
      changes.push({
        kind: "measure",
        date: day,
        field: "waist",
        value: round(88 - week * 0.35, 0.5),
        at,
      });
    if (n >= 50) {
      changes.push({
        kind: "intake",
        date: day,
        field: "kcal",
        value: round(2150 + noise(n) * 150, 10),
        at,
      });
      changes.push({
        kind: "intake",
        date: day,
        field: "protein",
        value: round(155 + noise(n + 1) * 15, 1),
        at,
      });
    }
  }
  return changes;
}

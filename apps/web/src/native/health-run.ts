// Brings Apple Health in line with the phone's data for the open account: one run at a time, a
// request during a run giving one more run after it, batches of 100, and only what Health
// confirmed recorded, so a run cut short starts again where it was.
import type { AccountDb } from "@/sync/db";
import {
  HEALTH_BATCH,
  type HealthObject,
  type HealthOutcome,
  type HealthProgress,
  health,
  healthProgress,
  markHistorySent,
  readHealth,
  changeWritten,
  recordWritten,
  type Written,
} from "./health";
import {
  afterOutcome,
  historyBefore,
  historyComplete,
  keyOf,
  movedWeighing,
  ownerOf,
  planHealth,
  weighingKey,
} from "./health-plan";

export type HealthRunner = {
  request(): void;
  foreground(): void;
  stop(): void;
  // Settles once no run is going, the batch Health is answering recorded.
  idle(): Promise<void>;
};

// A moved weigh-in whose removal Health failed this many runs goes back to this account's plan:
// two samples for a day beat one this account can neither edit nor delete.
export const MOVED_REMOVAL_TRIES = 5;

const IDLE: HealthProgress = { sending: null, pending: 0 };

type Type = "workouts" | "weighings";
const typeOf = (o: HealthObject): Type =>
  o.kind === "workout" || o.kind === "workoutRemoved" ? "workouts" : "weighings";

export function createHealthRunner(
  db: AccountDb,
  userId: string,
  // Told when a run is over, so the page reads the stored state again.
  changed: () => void,
  now: () => number = Date.now,
): HealthRunner {
  const owner = ownerOf(userId);
  let running = false;
  let current: Promise<void> = Promise.resolve();
  let again = false;
  let stopped = false;
  // A write access withdrawn in iOS: that type waits for the next foreground.
  const blocked: Record<Type, boolean> = { workouts: false, weighings: false };

  async function once(): Promise<void> {
    const { settings, written } = await readHealth(db);
    // Off: not one call to Health. Off, unavailable or stopped, no earlier run's progress (perhaps
    // another account's) stays on screen.
    if (!settings.on) return healthProgress.set(IDLE);
    const status = await health({ op: "status" });
    if (!status.available) return healthProgress.set(IDLE);
    const tx = db.transaction(["workouts", "sets", "weights"]);
    const [workouts, sets, weights] = await Promise.all([
      tx.objectStore("workouts").getAll(),
      tx.objectStore("sets").getAll(),
      tx.objectStore("weights").getAll(),
    ]);
    // Weigh-ins another owner wrote (moved by an attach) go first, each removed under its own
    // identifier; a day whose sample Health still holds is not written again under this owner's,
    // so Health never holds two weigh-ins for one day. The entry stays until Health confirms.
    const moved = Object.keys(written).flatMap((key) => {
      const m = movedWeighing(key);
      return m ? [{ key, ...m }] : [];
    });
    const heldElsewhere = new Set<string>();
    const weighingsOpen = status.weighings === "allowed" && !blocked.weighings;
    for (let i = 0; i < moved.length; i += HEALTH_BATCH) {
      const batch = moved.slice(i, i + HEALTH_BATCH);
      const outcomes: HealthOutcome[] =
        stopped || !weighingsOpen
          ? []
          : await health({
              op: "apply",
              objects: batch.map(({ owner, date }): HealthObject => ({
                kind: "weighingRemoved",
                owner,
                date,
              })),
            }).then(
              (r) => r.outcomes,
              (): HealthOutcome[] => [],
            );
      const handed: string[] = [];
      await changeWritten(db, (stored) => {
        let next = { ...stored };
        batch.forEach((m, k) => {
          const outcome = outcomes[k];
          if (outcome === "denied") blocked.weighings = true;
          const kept = next[m.key];
          if (!kept) return;
          const tries = ("tries" in kept ? (kept.tries ?? 0) : 0) + (outcome === "failed" ? 1 : 0);
          if (outcome !== "removed" && tries < MOVED_REMOVAL_TRIES) {
            heldElsewhere.add(m.date);
            if (outcome === "failed" && (kept.state === "weighing" || kept.state === "removed"))
              next[m.key] = { ...kept, tries };
            return;
          }
          if (outcome !== "removed") handed.push(m.date);
          // The day becomes this account's: an entry of its own, no longer holding a weigh-in,
          // so the plan writes it whatever the account's turn-on, and compares no value.
          const own = weighingKey(m.date);
          next = Object.fromEntries(Object.entries(next).filter(([key]) => key !== m.key));
          // Only a sample Health held is handed back; a day already removed is simply dropped.
          if (kept.state === "weighing" && !next[own])
            next[own] = { state: "removed", version: kept.version };
        });
        return next;
      });
      if (handed.length > 0)
        console.warn("health: a moved weigh-in Health would not remove stays:", handed.length);
      Object.assign(written, (await readHealth(db)).written);
    }
    const allowed = {
      workouts: status.workouts === "allowed" && !blocked.workouts,
      weighings: status.weighings === "allowed" && !blocked.weighings,
    };
    // Rows from before the setting went on, read before this run writes any of them.
    const before = historyBefore(
      { workouts, sets, weights, settings, written, now: now() },
      heldElsewhere,
    );
    const objects = planHealth({
      workouts,
      sets,
      weights,
      settings,
      written,
      allowed,
      now: now(),
      owner,
    }).filter(
      (o) =>
        !((o.kind === "weighing" || o.kind === "weighingRemoved") && heldElsewhere.has(o.date)),
    );
    const history = settings.history === "asked";
    const total = objects.length;
    let pending = 0;
    let off = false;
    healthProgress.set({ sending: history && total > 0 ? { done: 0, total } : null, pending: 0 });
    for (let i = 0; i < total; i += HEALTH_BATCH) {
      if (stopped) return healthProgress.set(IDLE);
      // Turned off meanwhile, or off and on again (a new turn-on with its own history choice):
      // nothing more of this plan goes. A batch already handed to iOS completes.
      const current = (await readHealth(db)).settings;
      if (!current.on || current.turnedOnAt !== settings.turnedOnAt) {
        off = true;
        break;
      }
      const batch = objects.slice(i, i + HEALTH_BATCH).filter((o) => !blocked[typeOf(o)]);
      const outcomes: HealthOutcome[] =
        batch.length === 0
          ? []
          : await health({ op: "apply", objects: batch }).then(
              (r) => r.outcomes,
              // Health locked or the bridge failing: the whole batch waits for the next run.
              () => batch.map(() => "unavailable" as const),
            );
      const entries: Record<string, Written> = {};
      batch.forEach((o, k) => {
        const outcome = outcomes[k] ?? "failed";
        if (outcome === "denied") blocked[typeOf(o)] = true;
        const kept = afterOutcome(o, outcome, written[keyOf(o)]);
        if (kept) entries[keyOf(o)] = kept;
        else if (outcome !== "denied") pending++;
      });
      await recordWritten(db, entries);
      const done = Math.min(total, i + HEALTH_BATCH);
      healthProgress.set({ sending: history ? { done, total } : null, pending });
    }
    // The history is sent once every object of it was taken, and only for the turn-on that
    // asked for it: turned off and on again meanwhile, it is offered anew.
    if (
      history &&
      !off &&
      pending === 0 &&
      !blocked.workouts &&
      !blocked.weighings &&
      historyComplete(before, allowed)
    )
      await markHistorySent(db, settings.turnedOnAt);
    healthProgress.set({ sending: null, pending: off ? 0 : pending });
    changed();
  }

  function request(): void {
    if (stopped) return;
    if (running) {
      again = true;
      return;
    }
    running = true;
    current = (async () => {
      do {
        again = false;
        await once().catch(() => {
          // The database closing or Health refusing its status (a build without the
          // entitlement): no « n sur N » stays on screen, and the next request tries again.
          healthProgress.set({ ...healthProgress.get(), sending: null });
        });
      } while (again && !stopped);
      running = false;
    })();
  }

  return {
    request,
    foreground() {
      blocked.workouts = false;
      blocked.weighings = false;
      request();
    },
    stop() {
      stopped = true;
    },
    idle: () => current,
  };
}

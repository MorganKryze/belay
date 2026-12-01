import type { Change, ProfileRow, TargetRow } from "@belay/shared/sync/schema";
import type { ExportRows } from "@belay/shared/sync/export/changes";
import { isNewer } from "@belay/shared/sync/merge";
import { isValidChange } from "@belay/shared/sync/valid";
import {
  ALL,
  type AccountDb,
  applyLocal,
  applyProgram,
  type BatchTimes,
  entryOf,
  localAt,
  write,
} from "./db";

// Réglages' export and import: loaded on demand, outside the startup bundle.

// What an import would do: the changes it writes and those the merge refuses, a rep range or
// warm-ups written for another measure than the slot's. A refusal is left out, never queued, and
// the rest still lands.
// `entries`: what was written, counted as the queue counts entries (a session with its sets is one).
// `efforts`: the sessions it gives a floor to; a clear is none.
export type Imported = { written: number; refused: number; entries: number; efforts: number };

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
  const counts: Imported = { written: 0, refused: 0, entries: 0, efforts: 0 };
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
        if (change.kind === "workout" && change.field === "effort" && change.value !== null)
          counts.efforts++;
        // An effort alone is no entry: the session is already counted, and its effort has its own count.
        if (change.kind === "workout" && change.field === "effort") continue;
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
): Promise<{ rows: ExportRows; queued: number; lastSync: string | null; open: boolean }> {
  const tx = db.transaction(ALL);
  // A séance open on the device, read with the rows.
  const active = tx.objectStore("activeSession").get("current");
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
    open: (await active) !== undefined,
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

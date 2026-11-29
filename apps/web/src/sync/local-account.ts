import { newId } from "@belay/shared";
import { deleteDB } from "idb";

// A local account: this device's own store, on no instance. Its id names the store and nothing
// else; it is kept until the store is gone, so an interrupted erase can always find it again.
const ID_KEY = "belay.localId";
// The local ids an erase has started on. Only a marked store is ever removed by a launch, so a
// store whose id was lost some other way stays on the device.
const ERASING_KEY = "belay.localErasing";

// "@local" is no instance's suffix: an instance is kept as its URL origin, which has a scheme.
export const localDbName = (id: string) => `belay.${id}@local`;

export function readLocalId(): string | null {
  try {
    return localStorage.getItem(ID_KEY);
  } catch {
    return null; // no storage: no local account to reopen
  }
}

// The local id, made once: a second call keeps the store already started.
export function startLocal(): string {
  const kept = readLocalId();
  if (kept !== null) return kept;
  const id = newId();
  localStorage.setItem(ID_KEY, id);
  return id;
}

function readMarked(): string[] {
  try {
    const v: unknown = JSON.parse(localStorage.getItem(ERASING_KEY) ?? "[]");
    return Array.isArray(v) ? v.filter((x): x is string => typeof x === "string") : [];
  } catch {
    return [];
  }
}

function writeMarked(ids: readonly string[]): void {
  if (ids.length === 0) localStorage.removeItem(ERASING_KEY);
  else localStorage.setItem(ERASING_KEY, JSON.stringify(ids));
}

// Removes one marked store, then its mark, then the local id if it was this one.
async function removeMarked(id: string): Promise<void> {
  await deleteDB(localDbName(id));
  writeMarked(readMarked().filter((m) => m !== id));
  if (readLocalId() === id) localStorage.removeItem(ID_KEY);
}

// Erases the local store: marked first, so a kill midway is finished by the next launch's sweep.
export async function forgetLocal(): Promise<void> {
  const id = readLocalId();
  if (id === null) return;
  writeMarked([...new Set([...readMarked(), id])]);
  await removeMarked(id);
}

// At launch: finishes the erases a kill or a failure cut short. An unmarked store always stays.
export async function sweepLocal(): Promise<void> {
  for (const id of readMarked()) await removeMarked(id);
}

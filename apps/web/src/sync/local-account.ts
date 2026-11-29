import { newId } from "@belay/shared";
import { deleteDB } from "idb";

// A local account: this device's own store, on no instance. Its id names the store and nothing
// else. An erase marks the id before it drops it, so an erase cut short is found again by the
// mark, and a marked id is never the current account.
const ID_KEY = "belay.localId";
// The local ids an erase has started on. Only a marked store is ever removed by a launch, so a
// store whose id was lost some other way stays on the device.
const ERASING_KEY = "belay.localErasing";

// "@local" is no instance's suffix: an instance is kept as its URL origin, which has a scheme.
export const localDbName = (id: string) => `belay.${id}@local`;

export function readLocalId(): string | null {
  try {
    const id = localStorage.getItem(ID_KEY);
    return id !== null && !readMarked().includes(id) ? id : null;
  } catch {
    return null; // no storage: no local account to reopen
  }
}

// « Utilisation locale » chosen: always a new id, never one kept or marked before, so a new
// local account never opens what an earlier one left.
export function startLocal(): string {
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

// Removes one marked store, then its mark. The id, if still kept, goes before the store.
async function removeMarked(id: string): Promise<void> {
  if (localStorage.getItem(ID_KEY) === id) localStorage.removeItem(ID_KEY);
  await deleteDB(localDbName(id));
  writeMarked(readMarked().filter((m) => m !== id));
}

// Erases the local store: marked, the id dropped, then removed; a kill midway is finished by the
// next launch's sweep.
export async function forgetLocal(): Promise<void> {
  const id = readLocalId();
  if (id === null) return;
  writeMarked([...readMarked(), id]);
  await removeMarked(id);
}

// At launch, before any store opens: finishes the erases a kill or a failure cut short. An
// unmarked store always stays.
export async function sweepLocal(): Promise<void> {
  for (const id of readMarked()) await removeMarked(id);
}

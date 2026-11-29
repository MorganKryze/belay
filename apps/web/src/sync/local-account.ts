import { newId } from "@belay/shared";
import { deleteDB } from "idb";
import { writeMedia } from "@/lib/media-flag";
import {
  clearTokenForget,
  LOCAL_ERASING_KEY,
  LOCAL_ID_KEY,
  markTokenForget,
  readLocalId,
  readMarkedLocal,
} from "@/lib/local-mode";
import { forgetInstance, isNative, nativeSession } from "@/lib/platform";
import { clearLastUser } from "./last-user";

export { readLocalId };

// A local account: this device's own store, on no instance. Its id names the store and nothing
// else. An erase marks the id before it drops it, so an erase cut short is found again by the
// mark, and a marked id is never the current account.

// "@local" is no instance's suffix: an instance is kept as its URL origin, which has a scheme.
export const localDbName = (id: string) => `belay.${id}@local`;

// « Utilisation locale » chosen: the device's local account if one is kept and unmarked (another
// tab's, say), else a new id, never one an erase marked.
// A session kept from before goes with its instance, the token included: an erase of the local
// account and a relaunch must never sign back into it, and nothing reaches that instance meanwhile.
// Under the browser's lock where it has one: two tabs starting at once read and mint in turn,
// so both get one id.
export function startLocal(): Promise<string> {
  const locks = typeof navigator === "undefined" ? undefined : navigator.locks;
  return locks ? locks.request(LOCAL_ID_KEY, mintLocal) : mintLocal();
}

async function mintLocal(): Promise<string> {
  const kept = readLocalId();
  if (kept !== null) return kept;
  clearLastUser();
  forgetInstance();
  writeMedia("off");
  const id = newId();
  localStorage.setItem(LOCAL_ID_KEY, id);
  await forgetToken();
  return id;
}

// The token goes from the native store; the flag stays until it has, so the next launch tries
// again (with no native session yet, the launch does it).
async function forgetToken(): Promise<void> {
  if (!isNative()) return;
  markTokenForget();
  const session = nativeSession();
  if (session === null) return;
  try {
    await session.forget();
    clearTokenForget();
  } catch (error) {
    console.error("local: token not forgotten:", error instanceof Error ? error.name : "unknown");
  }
}

function writeMarked(ids: readonly string[]): void {
  if (ids.length === 0) localStorage.removeItem(LOCAL_ERASING_KEY);
  else localStorage.setItem(LOCAL_ERASING_KEY, JSON.stringify(ids));
}

// Removes one marked store, then its mark. The id, if still kept, goes before the store.
async function removeMarked(id: string): Promise<void> {
  if (localStorage.getItem(LOCAL_ID_KEY) === id) localStorage.removeItem(LOCAL_ID_KEY);
  await deleteDB(localDbName(id));
  writeMarked(readMarkedLocal().filter((m) => m !== id));
}

// Erases the local store: marked, the id dropped, then removed; a kill midway is finished by the
// next launch's sweep.
// `id` is the erasing account's own: an id kept by then for another one stays.
// A delete the browser refuses leaves the store whole: its mark goes and its id comes back, so
// nothing is lost and the person can try again.
export async function forgetLocal(id: string): Promise<void> {
  writeMarked([...readMarkedLocal(), id]);
  try {
    await removeMarked(id);
  } catch (error) {
    writeMarked(readMarkedLocal().filter((m) => m !== id));
    if (localStorage.getItem(LOCAL_ID_KEY) === null) localStorage.setItem(LOCAL_ID_KEY, id);
    throw error;
  }
}

// At launch, before any store opens: finishes the erases a kill or a failure cut short. An
// unmarked store always stays.
export async function sweepLocal(): Promise<void> {
  for (const id of readMarkedLocal()) await removeMarked(id);
}

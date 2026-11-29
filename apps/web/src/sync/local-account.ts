import { newId } from "@belay/shared";
import { deleteDB } from "idb";
import { forgetConsent } from "@/lib/consent";
import { MEDIA_CACHE, writeMedia } from "@/lib/media-flag";
import {
  clearTokenForget,
  LOCAL_ERASING_KEY,
  LOCAL_ID_KEY,
  markTokenForget,
  readLocalId,
  readMarkedLocal,
} from "@/lib/local-mode";
import { forgetInstance, isNative, nativeSession, readInstance } from "@/lib/platform";
import { clearLastUser } from "./last-user";

export { readLocalId };

// A local account: this device's own store, on no instance. Its id names the store and nothing
// else. An erase marks the id before it drops it, so an erase cut short is found again by the
// mark, and a marked id is never the current account.

// "@local" is no instance's suffix: an instance is kept as its URL origin, which has a scheme.
export const localDbName = (id: string) => `belay.${id}@local`;

// « Utilisation locale » chosen: the device's local account if one is kept and unmarked (another
// tab's, say), else a new id. Never while an earlier erase is still marked: its sweep may yet
// finish, and the welcome says so meanwhile.
// A session kept from before goes with its instance, the token included: an erase of the local
// account and a relaunch must never sign back into it, and nothing reaches that instance meanwhile.
// Under the browser's locks where it has them: two tabs starting at once read and mint in turn,
// so both get one id, and no start runs during an erase or a sweep.
export function startLocal(): Promise<string> {
  const locks = typeof navigator === "undefined" ? undefined : navigator.locks;
  return locks
    ? locks.request(LOCAL_ID_KEY, () => underEraseLock(mintLocal))
    : underEraseLock(mintLocal);
}

// An earlier erase is still marked: the launch's sweep has not finished it yet.
export const erasePending = (): boolean => readMarkedLocal().length > 0;

async function mintLocal(): Promise<string> {
  const kept = readLocalId();
  if (kept !== null) return kept;
  if (erasePending()) throw new Error("an earlier erase is still finishing");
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

// What an erased local account leaves besides its store: the tools' memory, the loops seen, and
// any instance this device met meanwhile (its address, its token, a tap kept on its notice), so
// the relaunch shows the first screen, never that instance's account.
const TOOL_STATE_KEY = "belay.tools.v1";
async function forgetLeftovers(): Promise<void> {
  localStorage.removeItem(TOOL_STATE_KEY);
  try {
    await caches.delete(MEDIA_CACHE);
  } catch {
    // No Cache Storage: no loops kept.
  }
  const origin = readInstance();
  if (origin !== null) forgetConsent(origin);
  forgetInstance();
  clearLastUser();
  await forgetToken();
}

// Removes one marked store, then its mark. A delete the browser refuses keeps the mark: the next
// launch's sweep tries again.
async function removeMarked(id: string): Promise<void> {
  await deleteDB(localDbName(id));
  writeMarked(readMarkedLocal().filter((m) => m !== id));
}

// One erase or sweep at a time across the tabs, under the browser's lock where it has one.
function underEraseLock<T>(fn: () => Promise<T>): Promise<T> {
  const locks = typeof navigator === "undefined" ? undefined : navigator.locks;
  return locks ? locks.request("belay.localErase", fn) : fn();
}

// Erases the local store. The mark is the point of no return: the id is dropped and all the
// account leaves is cleaned up right after it, before the delete, so a refused delete or a kill
// leaves only the store, which never reopens and the next launch's sweep removes.
// `id` is the erasing account's own: an id kept by then for another one stays.
export async function forgetLocal(id: string): Promise<void> {
  writeMarked([...new Set([...readMarkedLocal(), id])]);
  await underEraseLock(async () => {
    if (localStorage.getItem(LOCAL_ID_KEY) === id) localStorage.removeItem(LOCAL_ID_KEY);
    await forgetLeftovers();
    await removeMarked(id);
  });
}

// At launch, before any store opens: finishes the erases a kill or a failure cut short. The
// cleanup runs again only while no local account is current (a kill between the mark and it); a
// current one's tools, loops and instance stay. An unmarked store always stays.
export function sweepLocal(): Promise<void> {
  return underEraseLock(async () => {
    const marked = readMarkedLocal();
    if (marked.length === 0) return;
    if (readLocalId() === null) await forgetLeftovers();
    for (const id of marked) {
      if (localStorage.getItem(LOCAL_ID_KEY) === id) localStorage.removeItem(LOCAL_ID_KEY);
      await removeMarked(id);
    }
  });
}

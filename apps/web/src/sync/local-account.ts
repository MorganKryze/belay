import { newId } from "@belay/shared";
import { deleteDB, openDB } from "idb";
import { forgetConsent } from "@/lib/consent";
import { MEDIA_CACHE, writeMedia } from "@/lib/media-flag";
import {
  clearAttach,
  forgetMarked,
  localDbName,
  LOCAL_ERASING_KEY,
  LOCAL_ID_KEY,
  markTokenForget,
  type LocalMark,
  readAttach,
  readLocalId,
  readMarks,
} from "@/lib/local-mode";
import { forgetInstance, isNative, nativeSession, readInstance } from "@/lib/platform";
import { clearLastUser, markErased } from "./last-user";

export { readLocalId };

// A local account: this device's own store, on no instance. Its id names the store and nothing
// else. An erase marks the id before it drops it, so an erase cut short is found again by the
// mark, and a marked id is never the current account.

export { localDbName };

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

// An earlier erase whose cleanup has not run yet (a kill cut it): no local start until the sweep
// has run it. A mark already cleaned holds only its old store, and blocks nothing.
export const erasePending = (): boolean => readMarks().some((m) => !m.cleaned);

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
  const session = nativeSession();
  if (session === null) {
    markTokenForget();
    return;
  }
  try {
    await forgetMarked(() => withTimeout(session.forget()));
  } catch (error) {
    console.error("local: token not forgotten:", error instanceof Error ? error.name : "unknown");
  }
}

function writeMarks(marks: readonly LocalMark[]): void {
  if (marks.length === 0) localStorage.removeItem(LOCAL_ERASING_KEY);
  else localStorage.setItem(LOCAL_ERASING_KEY, JSON.stringify(marks));
}
const setCleaned = (id: string) =>
  writeMarks(readMarks().map((m) => (m.id === id ? { id, cleaned: true } : m)));

// A native forget, a delete or a sweep that never answers: past it, the launch goes on and the
// marks stay for the next one.
const TIMEOUT_MS = 5000;
function withTimeout<T>(work: Promise<T>): Promise<T> {
  let timer: ReturnType<typeof setTimeout> | undefined;
  const late = new Promise<never>((_, reject) => {
    timer = setTimeout(() => reject(new Error("timed out")), TIMEOUT_MS);
  });
  return Promise.race([work, late]).finally(() => clearTimeout(timer));
}

// What an erased local account leaves besides its store: the tools' memory, the loops seen, and
// any instance this device met meanwhile (its address, its token, a tap kept on its notice), so
// the relaunch shows the first screen, never that instance's account.
const TOOL_STATE_KEY = "belay.tools.v1";
// The synchronous forgets come first: a slow cache or native side never leaves the instance kept.
async function forgetLeftovers(): Promise<void> {
  const origin = readInstance();
  if (origin !== null) forgetConsent(origin);
  forgetInstance();
  clearLastUser();
  localStorage.removeItem(TOOL_STATE_KEY);
  try {
    await withTimeout(caches.delete(MEDIA_CACHE));
  } catch {
    // No Cache Storage, or it never answered: no loops kept, or the next erase tries again.
  }
  await forgetToken();
}

// Removes one marked store, then its mark. A delete the browser refuses, or holds back past the
// timeout, keeps the mark: the next launch's sweep tries again.
async function removeMarked(id: string): Promise<void> {
  // Held back by a connection that has not closed yet: the other tabs close theirs as the delete
  // asks them to, and the timeout ends the wait for one that never does.
  const blocked = () => console.error("local: delete held back by an open connection");
  await withTimeout(deleteDB(localDbName(id), { blocked }));
  writeMarks(readMarks().filter((m) => m.id !== id));
}

// One erase or sweep at a time across the tabs, under the browser's lock where it has one.
// A start takes `belay.localId` first, then this one; nothing takes them the other way.
function underEraseLock<T>(fn: () => Promise<T>): Promise<T> {
  const locks = typeof navigator === "undefined" ? undefined : navigator.locks;
  return locks ? locks.request("belay.localErase", fn) : fn();
}

// Erases the local store. The mark is the point of no return, written not cleaned; the id is
// dropped, all the account leaves is cleaned up, and the mark says so before the delete is
// tried. A refused delete or a kill then leaves only the store, which never reopens and the
// sweep removes. `id` is the erasing account's own: an id kept by then for another one stays.
export async function forgetLocal(id: string): Promise<void> {
  // An attach left stopped goes with the local store, and the account store its preview pulled.
  const mark = readAttach();
  if (mark) await cancelAttach(mark.account, mark.origin, mark.run);
  if (!readMarks().some((m) => m.id === id)) writeMarks([...readMarks(), { id, cleaned: false }]);
  // Past the point of no return: the other tabs never open this store again.
  markErased(id);
  await underEraseLock(async () => {
    if (localStorage.getItem(LOCAL_ID_KEY) === id) localStorage.removeItem(LOCAL_ID_KEY);
    await forgetLeftovers();
    setCleaned(id);
    await removeMarked(id);
  });
}

// At launch, before any store opens: cleans up after a mark a kill left not cleaned, once, then
// tries each marked store's delete again. A cleaned mark is never cleaned again: an instance
// signed in since keeps its sign-in. A delete that fails or never answers keeps its mark for
// the next launch, and the launch goes on. An unmarked store always stays.
export function sweepLocal(): Promise<void> {
  return withTimeout(
    underEraseLock(async () => {
      // One cleanup for all the marks a kill left uncleaned.
      const uncleaned = readMarks().filter((m) => !m.cleaned);
      if (uncleaned.length > 0) {
        for (const { id } of uncleaned)
          if (localStorage.getItem(LOCAL_ID_KEY) === id) localStorage.removeItem(LOCAL_ID_KEY);
        await forgetLeftovers();
        for (const { id } of uncleaned) setCleaned(id);
      }
      for (const { id } of readMarks()) {
        await removeMarked(id).catch((error: unknown) => {
          console.error(
            "local: delete not finished:",
            error instanceof Error ? error.message : "unknown",
          );
        });
      }
    }),
  );
}

// After an attach the server acknowledged whole: the local store goes, and with it only what was
// the local account's own (its id and the tools' memory). The instance, its token and the
// consent stay: they are the account's now. The mark is written cleaned, so no sweep ever runs
// an erase's cleanup on it; a delete refused or held back is retried by the next launch's sweep.
export async function forgetAttached(id: string, run?: string): Promise<void> {
  await underEraseLock(async () => {
    if (localStorage.getItem(LOCAL_ID_KEY) === id) localStorage.removeItem(LOCAL_ID_KEY);
    localStorage.removeItem(TOOL_STATE_KEY);
    writeMarks([...readMarks().filter((m) => m.id !== id), { id, cleaned: true }]);
    // Past the point of no return, the account holding the data: a tab on this store goes on
    // to the account, never opening it again.
    markErased(id, true);
    // With the erase mark, not after the delete: a kill in between would leave a mark that a
    // later local resume reads as a stopped attach, dropping the store the account now holds.
    if (readAttach()?.run === run) clearAttach();
    // Told by message too: another tab may get the delete before this mark reaches it, and
    // without either it would wait on « loading » until a reload.
    if (typeof BroadcastChannel !== "undefined") {
      const told = new BroadcastChannel("belay.account"); // ponytail: the channel account.tsx listens on
      told.postMessage({ deleted: id, attached: true });
      told.close();
    }
    await removeMarked(id).catch((error: unknown) => {
      console.error(
        "local: delete not finished:",
        error instanceof Error ? error.message : "unknown",
      );
    });
  });
}

// The account store an attach's preview pulled, deleted when the attach goes no further: only
// one the attach created (its mark says `pulled`, see cancelAttach), and only while it holds nothing of its own to send (no queue, no refused entries), so a store an earlier
// sign-in left with unsent changes always stays. Named for the instance the attach went to.
export async function dropPulled(userId: string, origin: string): Promise<void> {
  const name = isNative() ? `belay.${userId}@${origin}` : `belay.${userId}`;
  try {
    if (!(await indexedDB.databases()).some((d) => d.name === name)) return;
    const db = await openDB(name);
    const names = [...db.objectStoreNames];
    const held =
      (names.includes("outbox") ? await db.count("outbox") : 0) +
      (names.includes("rejected") ? await db.count("rejected") : 0);
    db.close();
    if (held === 0) await withTimeout(deleteDB(name));
  } catch (error) {
    console.error("local: pulled store kept:", error instanceof Error ? error.name : "unknown");
  }
}

// « Pas maintenant », or an attach that goes no further: its mark and the store its preview
// pulled go; the local store stays as it was.
// `run`: the run that drops its own attach; a mark another run or account wrote since stays.
export async function cancelAttach(userId: string, origin: string, run?: string): Promise<void> {
  const mark = readAttach();
  if (mark && (mark.account !== userId || (run !== undefined && mark.run !== run))) return;
  const pulled = mark?.pulled === true;
  clearAttach();
  if (pulled) await dropPulled(userId, origin);
}

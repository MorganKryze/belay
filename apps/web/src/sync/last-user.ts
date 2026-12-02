// The account this device last signed in with, so the app opens it offline. Signing out clears
// it; the account's database stays and comes back with the next sign-in to that account.
export type LastUser = { id: string; displayName: string };
const KEY = "belay.lastUser";

export function readLastUser(): LastUser | null {
  try {
    const v: unknown = JSON.parse(localStorage.getItem(KEY) ?? "null");
    if (typeof v !== "object" || v === null) return null;
    const { id, displayName } = v as Record<string, unknown>;
    return typeof id === "string" && typeof displayName === "string" ? { id, displayName } : null;
  } catch {
    return null; // no storage (private mode) or unreadable JSON: no account to reopen
  }
}

export function writeLastUser({ id, displayName }: LastUser): void {
  try {
    localStorage.setItem(KEY, JSON.stringify({ id, displayName }));
  } catch {
    // Private mode: the account opens online only.
  }
}

export function clearLastUser(): void {
  try {
    localStorage.removeItem(KEY);
  } catch {
    // Nothing was kept.
  }
}

// The last account a tab erased, written at the erase's point of no return, before its store is
// deleted, with the time it was written. A tab never opens a store it names, so none creates it
// again, empty, after the delete; a tab whose store is deleted under it, after the message went
// out, reads here that it was erased. An attach names its local account too, `attached`: the data
// lives on in the account, so a tab on the local store goes on to it. A delete with no erase
// behind it (a sweep, a pulled store dropped) names no account here.
export type Erased = { id: string; at: number; attached?: true };
const ERASED_KEY = "belay.erased";

export function markErased(userId: string, attached = false): void {
  try {
    const erased: Erased = { id: userId, at: Date.now(), ...(attached && { attached: true }) };
    localStorage.setItem(ERASED_KEY, JSON.stringify(erased));
  } catch {
    // No storage: the message alone tells the tabs.
  }
}

export function readErased(): Erased | null {
  try {
    const raw = localStorage.getItem(ERASED_KEY);
    if (raw === null) return null;
    let v: unknown;
    try {
      v = JSON.parse(raw);
    } catch {
      return { id: raw, at: 0 }; // the bare id an earlier version wrote: any answer clears it
    }
    if (typeof v !== "object" || v === null) return null;
    const { id, at, attached } = v as Record<string, unknown>;
    if (typeof id !== "string" || typeof at !== "number") return null;
    return { id, at, ...(attached === true && { attached: true }) };
  } catch {
    return null;
  }
}

export function wasErased(userId: string): boolean {
  return readErased()?.id === userId;
}

// The server answered for that account, from a request sent after the erase: it lives, a
// restored backup say. An answer sent before the erase was computed before it and proves nothing.
export function clearErased(userId: string, sentAt: number): void {
  const erased = readErased();
  if (erased?.id !== userId || sentAt <= erased.at) return;
  try {
    localStorage.removeItem(ERASED_KEY);
  } catch {
    // Nothing was kept.
  }
}

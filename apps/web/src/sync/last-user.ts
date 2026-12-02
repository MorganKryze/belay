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
// deleted. A tab never opens a store it names, so none creates it again, empty, after the delete;
// a tab whose store is deleted under it, after the message went out, reads here that it was
// erased. A delete with no erase behind it (an attach, a sweep) names no account here.
const ERASED_KEY = "belay.erased";

export function markErased(userId: string): void {
  try {
    localStorage.setItem(ERASED_KEY, userId);
  } catch {
    // No storage: the message alone tells the tabs.
  }
}

export function wasErased(userId: string): boolean {
  try {
    return localStorage.getItem(ERASED_KEY) === userId;
  } catch {
    return false;
  }
}

// The server answered for that account: it lives, a restored backup say.
export function clearErased(): void {
  try {
    localStorage.removeItem(ERASED_KEY);
  } catch {
    // Nothing was kept.
  }
}

// Startup-safe and import-free: whether this device runs a local account, read by the network
// paths that must stay silent while it does.
export const LOCAL_ID_KEY = "belay.localId";
// The local ids an erase has started on: a marked id is never the current account again.
export const LOCAL_ERASING_KEY = "belay.localErasing";

// A mark says whether the erase's cleanup has run: the sweep cleans only a mark that has not, a
// kill cut in between. The old form, a list of ids, is read as not cleaned.
export type LocalMark = { id: string; cleaned: boolean };
export function readMarks(): LocalMark[] {
  try {
    const v: unknown = JSON.parse(localStorage.getItem(LOCAL_ERASING_KEY) ?? "[]");
    if (!Array.isArray(v)) return [];
    return v.flatMap((x: unknown): LocalMark[] => {
      if (typeof x === "string") return [{ id: x, cleaned: false }];
      const m = x as { id?: unknown; cleaned?: unknown } | null;
      return typeof m?.id === "string" ? [{ id: m.id, cleaned: m.cleaned === true }] : [];
    });
  } catch {
    return [];
  }
}

// "@local" is no instance's suffix: an instance is kept as its URL origin, which has a scheme.
export const localDbName = (id: string) => `belay.${id}@local`;

export const readMarkedLocal = (): string[] => readMarks().map((m) => m.id);

export function readLocalId(): string | null {
  try {
    const id = localStorage.getItem(LOCAL_ID_KEY);
    return id !== null && !readMarkedLocal().includes(id) ? id : null;
  } catch {
    return null; // no storage: no local account to reopen
  }
}

// Set when a local start asks the native side to drop an instance's token, cleared once it has:
// until then a launch clears it again and never signs in with it.
const TOKEN_FORGET_KEY = "belay.tokenForget";
export const tokenForgetPending = (): boolean => {
  try {
    return localStorage.getItem(TOKEN_FORGET_KEY) !== null;
  } catch {
    return false;
  }
};
export const markTokenForget = (): void => localStorage.setItem(TOKEN_FORGET_KEY, "1");
export const clearTokenForget = (): void => localStorage.removeItem(TOKEN_FORGET_KEY);

// An attach the person confirmed: the local store going into an account. Written before the first
// send and dropped once the local store is gone, so a launch in between resumes it. `most`: the
// batch size a 413 brought it down to. `sent`: every batch acknowledged, only the erase left.
export const ATTACH_KEY = "belay.attach";
export type AttachMark = { local: string; account: string; most: number; sent?: true };
export function readAttach(): AttachMark | null {
  try {
    const v = JSON.parse(localStorage.getItem(ATTACH_KEY) ?? "null") as Partial<AttachMark> | null;
    if (typeof v?.local !== "string" || typeof v.account !== "string") return null;
    const most = typeof v.most === "number" && v.most >= 1 ? Math.floor(v.most) : 500;
    return { local: v.local, account: v.account, most, ...(v.sent === true && { sent: true }) };
  } catch {
    return null;
  }
}
export const writeAttach = (mark: AttachMark): void =>
  localStorage.setItem(ATTACH_KEY, JSON.stringify(mark));
export const clearAttach = (): void => localStorage.removeItem(ATTACH_KEY);

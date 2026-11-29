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

// An attach the person confirmed: the local store sent into an account, kept until the local
// store is gone. `origin`: the instance it goes to; `batchSize`: what a 413 brought the batch down
// to. `state`: "preview" while the person reads what goes, before any send; "sending" while it runs; "offline" or "failed", a stop the next launch resumes;
// "refused", the server refused the changes in `refused`, which wait for the person (kept on this
// phone, or abandoned: `abandoned` then lists them and the finish goes on).
export const ATTACH_KEY = "belay.attach";
export type AttachState = "preview" | "sending" | "offline" | "failed" | "refused";
export type RefusedKey = { kind: string; key: string; field?: string; at: string; reason: string };
export type AttachMark = {
  account: string;
  origin: string;
  batchSize: number;
  state: AttachState;
  refused?: RefusedKey[];
  abandoned?: true;
  // The consent the server recorded for this account, before the pull: a resume needs it.
  consent?: { version: number; at: string };
  // The run that wrote it: a run writes only while the mark is still its own, so a mark cleared
  // meanwhile (an erase, « Pas maintenant ») stays cleared.
  run?: string;
  // The account store was not on the device before the preview: the attach created it, and only
  // then may a stop delete it.
  pulled?: true;
};
const STATES: readonly string[] = ["preview", "sending", "offline", "failed", "refused"];
export function readAttach(): AttachMark | null {
  try {
    const v = JSON.parse(localStorage.getItem(ATTACH_KEY) ?? "null") as Partial<AttachMark> | null;
    if (typeof v?.account !== "string" || typeof v.origin !== "string") return null;
    if (typeof v.state !== "string" || !STATES.includes(v.state)) return null;
    const batchSize =
      typeof v.batchSize === "number" && v.batchSize >= 1 ? Math.floor(v.batchSize) : 500;
    return {
      account: v.account,
      origin: v.origin,
      batchSize,
      state: v.state,
      ...(Array.isArray(v.refused) && { refused: v.refused }),
      ...(v.abandoned === true && { abandoned: true }),
      ...(typeof v.consent?.version === "number" &&
        typeof v.consent.at === "string" && {
          consent: { version: v.consent.version, at: v.consent.at },
        }),
      ...(typeof v.run === "string" && { run: v.run }),
      ...(v.pulled === true && { pulled: true }),
    };
  } catch {
    return null;
  }
}
export const writeAttach = (mark: AttachMark): void =>
  localStorage.setItem(ATTACH_KEY, JSON.stringify(mark));
export const clearAttach = (): void => localStorage.removeItem(ATTACH_KEY);

// A sign-in begun from local Réglages to send this phone's records: kept across the page's
// restart for that one instance, so Réglages opens the attach once, and only after it.
const ATTACH_SIGN_IN = "belay.attach.signIn";
// The address stored before that sign-in ("" for none): « Pas maintenant » puts it back.
const ATTACH_BEFORE = "belay.attach.before";
export function markAttachSignIn(origin: string, before: string | null = null): void {
  try {
    sessionStorage.setItem(ATTACH_SIGN_IN, origin);
    sessionStorage.setItem(ATTACH_BEFORE, before ?? "");
  } catch {
    // No storage: the sign-in comes back to Réglages with nothing to send.
  }
}
export function attachSignedIn(origin: string | null): boolean {
  try {
    return origin !== null && sessionStorage.getItem(ATTACH_SIGN_IN) === origin;
  } catch {
    return false;
  }
}
// A sign-in begun from local Réglages that did not succeed: Réglages says why, once.
const ATTACH_FAILED = "belay.attach.failed";
export type AttachFailure = "unavailable" | "expired" | "failed" | "denied";
export function markAttachFailed(reason: AttachFailure): void {
  try {
    sessionStorage.setItem(ATTACH_FAILED, reason);
  } catch {
    // No storage: Réglages comes back with nothing to say.
  }
}
export function takeAttachFailed(): AttachFailure | null {
  try {
    const reason = sessionStorage.getItem(ATTACH_FAILED);
    sessionStorage.removeItem(ATTACH_FAILED);
    return ["unavailable", "expired", "failed", "denied"].includes(reason ?? "")
      ? (reason as AttachFailure)
      : null;
  } catch {
    return null;
  }
}
// undefined: no sign-in marked; null: no address before it.
export function attachBefore(): string | null | undefined {
  try {
    const before = sessionStorage.getItem(ATTACH_BEFORE);
    return before === null ? undefined : before === "" ? null : before;
  } catch {
    return undefined;
  }
}
export function clearAttachSignIn(): void {
  try {
    sessionStorage.removeItem(ATTACH_SIGN_IN);
    sessionStorage.removeItem(ATTACH_BEFORE);
  } catch {
    // Nothing was kept.
  }
}

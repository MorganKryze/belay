import { isNative, readInstance } from "./platform";

// The consent to an instance's privacy notice, given before sign-in: kept on this device with the
// notice's version and the time of the tap until the server has recorded it. One per instance,
// so a consent to one server never stands for another; a new one replaces the older version.
// `account`: the first account that tried to send it. The tap was that person's: another account
// signing in on this instance is never given it, and is asked again.
export type KeptConsent = { version: number; at: string; account?: string };
const KEY = "belay.consent";

type Kept = Record<string, KeptConsent>;

function readAll(): Kept {
  try {
    const v: unknown = JSON.parse(localStorage.getItem(KEY) ?? "{}");
    return typeof v === "object" && v !== null ? (v as Kept) : {};
  } catch {
    return {}; // no storage (private mode) or unreadable JSON: nothing kept
  }
}

function writeAll(kept: Kept): void {
  try {
    if (Object.keys(kept).length === 0) localStorage.removeItem(KEY);
    else localStorage.setItem(KEY, JSON.stringify(kept));
  } catch {
    // Private mode: the notice is asked again when the sync meets the server's refusal.
  }
}

// The instance this device talks to: the page's own server in a browser, the stored one in the app.
export const consentOrigin = (): string | null =>
  isNative() ? readInstance() : window.location.origin;

// A tap no sign-in has claimed serves the sign-in it was given for, which ends well within this:
// an older one is forgotten, so a sign-in opened some other way never posts it.
const UNCLAIMED_MS = 10 * 60_000;

export function keptConsent(origin: string): KeptConsent | null {
  const kept = readAll()[origin];
  if (typeof kept !== "object" || kept === null) return null;
  const { version, at, account } = kept as Record<string, unknown>;
  if (typeof version !== "number" || typeof at !== "string") return null;
  if (typeof account === "string") return { version, at, account };
  if (!(Date.now() - Date.parse(at) <= UNCLAIMED_MS)) {
    forgetConsent(origin);
    return null;
  }
  return { version, at };
}

export function keepConsent(origin: string, version: number, at: string, account?: string): void {
  writeAll({ ...readAll(), [origin]: account ? { version, at, account } : { version, at } });
}

export function forgetConsent(origin: string): void {
  writeAll(Object.fromEntries(Object.entries(readAll()).filter(([o]) => o !== origin)));
}

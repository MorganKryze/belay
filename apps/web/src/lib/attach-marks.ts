import { ATTACH_BEFORE_KEY } from "@/lib/local-mode";
// What a sign-in begun from local Réglages leaves for the screens after it: why it failed, and
// the address stored before it. Read by lazy screens only, so the startup never carries it.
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
    const before = sessionStorage.getItem(ATTACH_BEFORE_KEY);
    return before === null ? undefined : before === "" ? null : before;
  } catch {
    return undefined;
  }
}

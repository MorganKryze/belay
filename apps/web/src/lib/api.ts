import { clearLastUser, readLastUser } from "@/sync/last-user";
import { MEDIA_CACHE, writeMedia } from "./media-flag";
import { apiFetch, isNative, nativeSession, readInstance } from "./platform";

import { consentOrigin, forgetConsent, type KeptConsent } from "./consent";

// `consent`: the notice version and time the server holds for this account, if any;
// `consentVersion`: the instance's current notice.
export type Me = {
  id: string;
  displayName: string;
  media?: boolean;
  consent?: KeptConsent | null;
  consentVersion?: number;
};

// Public: read before any sign-in, for the consent screen.
export type Instance = { consentVersion: number; privacy?: Record<string, unknown> };

export async function fetchInstance(): Promise<Instance> {
  const res = await apiFetch("/api/instance");
  if (!res.ok) throw new Error(`GET /api/instance: ${res.status}`);
  const body = (await res.json()) as Partial<Instance>;
  if (typeof body.consentVersion !== "number")
    throw new Error("GET /api/instance: no consent version");
  return { consentVersion: body.consentVersion, privacy: body.privacy };
}

const postJson = (
  path: string,
  body: unknown,
  send: (path: string, init: RequestInit) => Promise<Response> = apiFetch,
) =>
  send(path, {
    method: "POST",
    headers: { "content-type": "application/json" },
    body: JSON.stringify(body),
  });

// 204 when recorded, or already recorded for that version. 409 `consent_version`: the instance's
// notice is not the one the person read; 409 `wrong_account`: the session is another account's.
// 410: the account is deleted. Anything else, the network included, leaves it kept for the next
// try.
// The body names the account: the server refuses it for a session held by another one.
export async function postConsent(
  kept: KeptConsent,
  account: string,
  // An attach posts it while the store is still local, through its own fetch.
  send?: (path: "/api/consent", init: RequestInit) => Promise<Response>,
): Promise<"recorded" | "outdated" | "refused" | "deleted" | "unreached"> {
  try {
    const res = await postJson(
      "/api/consent",
      { version: kept.version, at: kept.at, account },
      send as ((path: string, init: RequestInit) => Promise<Response>) | undefined,
    );
    if (res.status === 204) return "recorded";
    // Only the server's own answer counts; a proxy's 409 or 410 page is retried.
    const body = (await res.json().catch(() => null)) as { error?: unknown } | null;
    if (res.status === 409 && body?.error === "consent_version") return "outdated";
    // The session is another account's: the tap was not theirs, so it is sent nowhere.
    if (res.status === 409 && body?.error === "wrong_account") return "refused";
    if (res.status === 410 && body?.error === "account_deleted") return "deleted";
  } catch {
    // Offline: retried before the next sync.
  }
  return "unreached";
}

// Erases the account the screen shows on the server. The server's 410 means it is already gone:
// a retry after a lost 204. 409 `wrong_account`: the session is now another account's, and
// nothing was deleted. Anything else, a proxy's page or the network, deleted nothing known.
export async function deleteAccount(
  account: string,
): Promise<"deleted" | "wrong_account" | "failed"> {
  try {
    const res = await postJson("/api/me/delete", { account });
    if (res.status === 204) return "deleted";
    const body = (await res.json().catch(() => null)) as { error?: unknown } | null;
    // Gone, as the browser's one cookie says: only this account's if the cookie is still its own.
    if (res.status === 410 && body?.error === "account_deleted")
      return readLastUser()?.id === account ? "deleted" : "wrong_account";
    if (res.status === 409 && body?.error === "wrong_account") return "wrong_account";
  } catch {
    // Offline: nothing deleted, said as a failure.
  }
  return "failed";
}

export async function fetchMe(): Promise<Me | null> {
  // The app has no instance address yet: there is nobody to ask.
  if (isNative() && readInstance() === null) return null;
  const res = await apiFetch("/api/me");
  if (res.status === 401) return null;
  if (!res.ok) throw new Error(`GET /api/me: ${res.status}`);
  const me = (await res.json()) as Me;
  writeMedia(me.media === true ? "on" : "off");
  return me;
}

// Throws (and never navigates) on any failure, so the caller can tell the user. Once signed out,
// the device forgets which account to open; that account's data stays on it.
export async function logout(): Promise<void> {
  const native = isNative();
  const res = await apiFetch(
    "/auth/logout",
    // The server's cross-site guard reads a POST with no type as a form; the app's is JSON.
    native
      ? { method: "POST", headers: { "content-type": "application/json" }, body: "{}" }
      : { method: "POST" },
  );
  if (!res.ok) throw new Error(`POST /auth/logout: ${res.status}`);
  // The app goes back to its own start, the sign-in step.
  let target = "/";
  if (native) {
    // The identity provider's session never outlives the sign-in sheet, which keeps nothing.
    await nativeSession()?.forget();
  } else {
    const body: unknown = await res.json().catch(() => null);
    const redirectTo =
      body !== null && typeof body === "object"
        ? (body as Record<string, unknown>).redirectTo
        : undefined;
    if (typeof redirectTo !== "string" || redirectTo === "") {
      throw new Error("POST /auth/logout: response has no redirectTo");
    }
    target = redirectTo;
  }
  clearLastUser();
  // A tap on the notice serves one sign-in: the next one reads the notice again.
  const origin = consentOrigin();
  if (origin !== null) forgetConsent(origin);
  // The loops seen on this device leave with the account; no Cache Storage still signs out.
  try {
    await caches.delete(MEDIA_CACHE);
  } catch {
    // Nothing to forget.
  }
  window.location.assign(target);
}

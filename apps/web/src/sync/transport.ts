import { type SyncRequest, SyncResponseSchema } from "@belay/shared/sync/schema";
import { apiFetch } from "@/lib/platform";
import type { SendResult } from "./engine";
import { readLastUser } from "./last-user";

const errorOf = async (res: Response): Promise<unknown> =>
  ((await res.json().catch(() => null)) as { error?: unknown } | null)?.error;

// A request that hangs (a captive portal at the gym) would hold the sync lock for good.
const TIMEOUT_MS = 20_000;

export function postSync(request: SyncRequest): Promise<SendResult> {
  return sendSync(request, (init) => apiFetch("/api/sync", init));
}

// The request and its answer read, through `post`: the general fetch, or the attach's own, which
// only the attach's module holds.
export async function sendSync(
  request: SyncRequest,
  post: (init: RequestInit) => Promise<Response>,
): Promise<SendResult> {
  let res: Response;
  try {
    // In a browser the page's own server with the cookie; in the app the stored instance with the
    // token, and no request at all before an address is known.
    res = await post({
      method: "POST",
      headers: { "content-type": "application/json" },
      body: JSON.stringify(request),
      signal: AbortSignal.timeout(TIMEOUT_MS),
    });
  } catch {
    return { kind: "offline" };
  }
  // 409: the browser's session now belongs to another account. Either way, sign in again.
  if (res.status === 401 || res.status === 409) return { kind: "expired" };
  if (res.status === 413) return { kind: "too_large" };
  // Only the server's own answer counts: a proxy's 403 or 410 page is a failure, never a reason
  // to hold the queue or erase the account.
  if (res.status === 403 || res.status === 410) {
    const error = await errorOf(res);
    // The account has not agreed to this instance's notice: held until it does.
    if (res.status === 403 && error === "consent_required") return { kind: "consent" };
    // Deleted on another device, and the browser's one cookie is still this account's: erased.
    // A cookie now another account's (signed in from another tab) only ended this one's session.
    if (res.status === 410 && error === "account_deleted")
      return readLastUser()?.id === request.account ? { kind: "deleted" } : { kind: "expired" };
    return { kind: "failed" };
  }
  if (!res.ok) return { kind: "failed" };
  const parsed = SyncResponseSchema.safeParse(await res.json().catch(() => null));
  return parsed.success ? { kind: "ok", response: parsed.data } : { kind: "failed" };
}

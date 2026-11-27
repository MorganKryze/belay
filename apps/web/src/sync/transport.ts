import { type SyncRequest, SyncResponseSchema } from "@belay/shared/sync/schema";
import { apiFetch } from "@/lib/platform";
import type { SendResult } from "./engine";

// A request that hangs (a captive portal at the gym) would hold the sync lock for good.
const TIMEOUT_MS = 20_000;

export async function postSync(request: SyncRequest): Promise<SendResult> {
  let res: Response;
  try {
    // In a browser the page's own server with the cookie; in the app the stored instance with the
    // token, and no request at all before an address is known.
    res = await apiFetch("/api/sync", {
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
  // The account has not agreed to this instance's notice: held until it does.
  if (res.status === 403) return { kind: "consent" };
  // The account was deleted on another device: this one erases its copy.
  if (res.status === 410) return { kind: "deleted" };
  if (!res.ok) return { kind: "failed" };
  const parsed = SyncResponseSchema.safeParse(await res.json().catch(() => null));
  return parsed.success ? { kind: "ok", response: parsed.data } : { kind: "failed" };
}

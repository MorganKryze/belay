import { fitBatch } from "@belay/shared/sync/batch";
import { MAX_CHANGES } from "@belay/shared/sync/limits";
import type { SyncRequest, SyncResponse } from "@belay/shared/sync/schema";
import { type AccountDb, applyServer, readCursor, readOutbox } from "./db";

// What the banners show: nothing for idle and syncing.
// consent: the server holds no consent to its notice, the queue waits for one (the app shows the
// notice); deleted: the account is gone on the server, the account erases this device's copy.
export type SyncStatus =
  | "idle"
  | "syncing"
  | "offline"
  | "expired"
  | "failed"
  | "instance-ahead"
  | "instance-behind"
  | "consent"
  | "deleted";
// too_large: the request passed a size limit on the way (413); the next one carries fewer.
export type SendResult =
  | { kind: "ok"; response: SyncResponse }
  | { kind: "offline" | "expired" | "failed" | "too_large" | "consent" | "deleted" };
export type Send = (request: SyncRequest) => Promise<SendResult>;

export interface SyncEngine {
  sync(): Promise<void>; // now; concurrent calls share one run
  refresh(): Promise<void>; // the run already going if any (its pull is fresh enough), else sync()
  schedule(): void; // after an entry, debounced
  start(): () => void; // syncs at once and on every trigger; returns the stop function
  status(): SyncStatus;
  subscribe(listener: () => void): () => void;
  // After each landed sync, once onSynced is done; added after one has landed, called at once.
  // For the phone's modules loaded later (Apple Health): a call in the account's onSynced would put
  // their code in the startup bundle and hold this account's sync lock while Health answers, and
  // the launch's first sync lands before they mount.
  onLanded(listener: () => void): () => void;
}

// A server bug answering hasMore forever must not spin the phone: the next trigger goes on.
const MAX_ROUNDS = 50;

export function createSyncEngine({
  userId,
  db,
  send,
  onApplied,
  onSynced,
  debounceMs = 1000,
  locks = "locks" in navigator ? navigator.locks : undefined,
  checkVersion,
  beforeSend,
}: {
  userId: string;
  db: AccountDb;
  send: Send;
  onApplied: () => void;
  // After a run that reached the server and applied everything: what is stored now is current.
  onSynced?: () => Promise<void>;
  debounceMs?: number;
  locks?: Pick<LockManager, "request">;
  // The instance's contract against this build's, asked inside the run before sending: at start,
  // after a return to the foreground and after a failed send. While they differ the queue is
  // held: nothing sent, nothing pulled. "unreached" changes nothing and leaves the check owed.
  checkVersion?: () => Promise<"instance-ahead" | "instance-behind" | null | "unreached">;
  // Inside the run, before anything is sent (a consent kept on the device and not yet recorded).
  // Its failure is left to the send: the server's answer says what holds.
  beforeSend?: () => Promise<void>;
}): SyncEngine {
  // The last answer that reached the instance.
  let held: "instance-ahead" | "instance-behind" | null = null;
  let checkOwed = checkVersion !== undefined;
  // Counts the returns to the foreground: an answer asked before the latest one is stale.
  let returns = 0;
  let status: SyncStatus = "idle";
  // Set by stop(), right before the account closes the database: a run under way ends there.
  let stopped = false;
  const listeners = new Set<() => void>();
  const landed = new Set<() => void>();
  let hasLanded = false;
  // Halved after each 413, so a batch refused for its size is never sent again as it was. Kept
  // for the engine's life: the proxy that refused it stays in the way, and the next run would
  // only meet the same refusals again. A new engine (the next launch) starts at MAX_CHANGES.
  let most = MAX_CHANGES;
  const set = (next: SyncStatus) => {
    if (next === status) return;
    status = next;
    for (const listener of listeners) listener();
  };

  // Oldest 500 first, with the cursor; on 200 the sent changes leave the queue. Again while
  // the queue holds changes (entered meanwhile, or beyond 500) or the server has more rows.
  async function rounds(): Promise<void> {
    while (checkVersion && checkOwed) {
      const asked = returns;
      const answer = await checkVersion();
      if (stopped) return;
      // Asked before the latest return: a mismatch still holds, a match or no network cannot
      // release nor end the check; asked again.
      if (asked !== returns) {
        if (answer && answer !== "unreached") held = answer;
        continue;
      }
      if (answer === "unreached") break;
      held = answer;
      checkOwed = false;
    }
    if (held) return set(held);
    set("syncing");
    await beforeSend?.().catch(() => {});
    if (stopped) return;
    try {
      let complete = false;
      for (let round = 0; round < MAX_ROUNDS; round++) {
        const queued = await readOutbox(db, most);
        const cursor = await readCursor(db);
        const batch = fitBatch(queued, (e) => e.change, { account: userId, cursor }, most);
        if (stopped) return;
        const result = await send({ account: userId, cursor, changes: batch.map((e) => e.change) });
        if (stopped) return; // the batch stays queued: the next sync sends it again, a no-op once merged
        if (result.kind === "too_large" && batch.length > 1) {
          most = Math.floor(batch.length / 2);
          continue;
        }
        if (result.kind === "too_large") return set("failed");
        if (result.kind !== "ok") {
          if (result.kind === "failed") checkOwed = checkVersion !== undefined;
          return set(result.kind);
        }
        await applyServer(db, batch, result.response);
        onApplied();
        if (!result.response.hasMore && (await readOutbox(db, 1)).length === 0) {
          complete = true;
          break;
        }
      }
      // Out of rounds with changes still queued (a long queue behind a strict proxy, its 413s
      // counted as rounds): still syncing, and another run follows instead of an idle banner.
      if (!complete && (await readOutbox(db, 1)).length > 0) {
        if (!stopped) schedule();
        return;
      }
      set("idle");
      // Only a pull that reached the end: rows come in server order, a half-pulled session
      // would look forgotten.
      if (complete) {
        await onSynced?.().catch(() => {}); // a failure here leaves the next sync to try again
        if (stopped) return;
        // Told after the run, not awaited: a listener never holds this account's sync, and its
        // failure is never the sync's.
        hasLanded = true;
        for (const listener of landed) queueMicrotask(listener);
      }
    } catch (error) {
      if (stopped) return; // stop() closed the database under the run: not a failure
      console.error(
        "sync: local database failed:",
        error instanceof Error ? error.name : "unknown",
      );
      set("failed"); // the local database failed; the queue is untouched
    }
  }

  // One sender at a time across every tab of this account.
  // ponytail: without the Web Locks API (Safari before 15.4) two tabs may send the same batch;
  // the server's merge turns the second into a no-op. Upgrade: elect a leader tab.
  const locked = () => (locks ? locks.request(`belay.sync.${userId}`, rounds) : rounds());

  let running: Promise<void> | null = null;
  let again = false;
  function sync(): Promise<void> {
    if (running) {
      again = true;
      return running;
    }
    running = (async () => {
      do {
        again = false;
        await locked();
      } while (again);
    })().finally(() => {
      running = null;
    });
    return running;
  }

  // Unlike sync(), never queues a second run: Home opening with the app would sync twice.
  const refresh = () => running ?? sync();

  let timer: ReturnType<typeof setTimeout> | undefined;
  function schedule() {
    clearTimeout(timer);
    timer = setTimeout(() => void sync(), debounceMs);
  }

  function start() {
    const onOnline = () => void sync();
    const onOffline = () => {
      if (!held) set("offline"); // the hold says more than the network does
    };
    const onVisible = () => {
      if (document.visibilityState !== "visible") return;
      returns++;
      checkOwed = checkVersion !== undefined;
      void sync();
    };
    window.addEventListener("online", onOnline);
    window.addEventListener("offline", onOffline);
    document.addEventListener("visibilitychange", onVisible);
    void sync();
    return () => {
      window.removeEventListener("online", onOnline);
      window.removeEventListener("offline", onOffline);
      document.removeEventListener("visibilitychange", onVisible);
      clearTimeout(timer);
      stopped = true;
      hasLanded = false; // a listener added later would run against a closed database
    };
  }

  return {
    sync,
    refresh,
    schedule,
    start,
    status: () => status,
    subscribe(listener) {
      listeners.add(listener);
      return () => listeners.delete(listener);
    },
    onLanded(listener) {
      landed.add(listener);
      if (hasLanded) queueMicrotask(listener);
      return () => landed.delete(listener);
    },
  };
}

import { fitBatch } from "@belay/shared/sync/batch";
import {
  changesFromRows,
  type Counts,
  countsOf,
  type Overlap,
  sidedOverlaps,
} from "@belay/shared/sync/export/changes";
import { MAX_CHANGES } from "@belay/shared/sync/limits";
import type { SyncRequest } from "@belay/shared/sync/schema";
import {
  type AttachMark,
  clearAttach,
  readAttach,
  readLocalId,
  writeAttach,
} from "@/lib/local-mode";
import { type AccountDb, applyServer, openAccountDb, readCursor, readOutbox } from "./db";
import { importChanges, readExportRows } from "./db-export";
import type { SendResult } from "./engine";
import { forgetAttached } from "./local-account";
import { postSync } from "./transport";

// The attach: this device's local records sent into the account just signed in, once the person
// has seen what goes. Loaded on demand, only when an attach is shown, started or resumed.

type Send = (request: SyncRequest) => Promise<SendResult>;
type Refusal = Exclude<SendResult["kind"], "ok">;

// The one send that may leave while the store is local.
export const attachSend: Send = (request) => postSync(request, { attaching: true });

// What the preview shows: the local records as a person counts them, the changes that would
// reach the account, and each value both sides hold, with the side the sync's merge keeps.
export type AttachPlan = {
  counts: Counts;
  changes: number;
  overlaps: (Overlap & { kept: "local" | "account" })[];
};

// Reads only: nothing is written into either store, nothing is sent. The account's store has
// been pulled whole before (`pullAccount`), so its overlaps are the server's.
export async function planAttach(local: AccountDb, account: AccountDb): Promise<AttachPlan> {
  const [mine, theirs] = [await readExportRows(local), await readExportRows(account)];
  const { written } = await importChanges(account, changesOf(mine), { dry: true });
  return {
    counts: countsOf(mine),
    changes: written,
    overlaps: sidedOverlaps(theirs, mine).map((o) => ({
      ...o,
      kept: o.kept === "incoming" ? "local" : "account",
    })),
  };
}

const changesOf = (rows: Awaited<ReturnType<typeof readExportRows>>) =>
  changesFromRows(rows, new Date().toISOString());

// The account's rows, pulled to the end with no change in the request.
export async function pullAccount(
  account: AccountDb,
  userId: string,
  send: Send,
): Promise<Refusal | null> {
  for (let round = 0; round < MAX_ROUNDS; round++) {
    const result = await send({ account: userId, cursor: await readCursor(account), changes: [] });
    if (result.kind !== "ok") return result.kind;
    await applyServer(account, [], result.response);
    if (!result.response.hasMore) return null;
  }
  return "failed";
}

// A server answering hasMore forever, or a proxy halving down to one change: the attach stops
// and the next launch resumes it.
const MAX_ROUNDS = 1000;

// The Health import's state (which days it read and wrote) goes with the records, unless the
// account already has its own.
export async function moveHealthState(local: AccountDb, account: AccountDb): Promise<void> {
  const keys = (await local.getAllKeys("meta")).filter(
    (k): k is string => typeof k === "string" && k.startsWith("health."),
  );
  for (const key of keys)
    if ((await account.get("meta", key)) === undefined)
      await account.put("meta", await local.get("meta", key), key);
}

const HANDED = "attach.handed";

export type AttachResult = { kind: "done"; refused: number } | { kind: "stopped"; reason: Refusal };

// The person said « Envoyer ». The mark first, so a stop at any point resumes here: the local
// rows go into the account's store as an import does (a second run writes nothing the first
// did), then the account's queue is sent in the server's batches until the server has
// acknowledged every one and has nothing more to send back. Any refusal (consent, another
// account, offline) stops it with everything local. Only then is the local store erased; the
// instance, its token and the consent are the account's now and stay.
export async function runAttach({
  local,
  account,
  localId,
  userId,
  send,
}: {
  local: AccountDb;
  account: AccountDb;
  localId: string;
  userId: string;
  send: Send;
}): Promise<AttachResult> {
  const kept = readAttach();
  let mark: AttachMark =
    kept?.local === localId && kept.account === userId
      ? kept
      : { local: localId, account: userId, most: MAX_CHANGES };
  writeAttach(mark);
  let refused = 0;
  if (!mark.sent) {
    if ((await local.get("meta", HANDED)) !== true) {
      await importChanges(account, changesOf(await readExportRows(local)));
      await moveHealthState(local, account);
      await local.put("meta", true, HANDED);
    }
    const sent = await sendAll(account, userId, send, mark, (n) => (refused += n));
    if (typeof sent !== "object") return { kind: "stopped", reason: sent };
    mark = { ...sent, sent: true };
    writeAttach(mark);
  }
  local.close();
  await forgetAttached(localId);
  clearAttach();
  return { kind: "done", refused };
}

// The account's queue, oldest first, in batches the server takes; a 413 halves the next batch,
// and the halving is kept in the mark for a resume. A refused change (an id another account
// holds comes back unknown) leaves the queue for the refused list: it is never sent again.
async function sendAll(
  account: AccountDb,
  userId: string,
  send: Send,
  mark: AttachMark,
  onRefused: (n: number) => void,
): Promise<AttachMark | Refusal> {
  let { most } = mark;
  for (let round = 0; round < MAX_ROUNDS; round++) {
    const cursor = await readCursor(account);
    const batch = fitBatch(
      await readOutbox(account, most),
      (e) => e.change,
      { account: userId, cursor },
      most,
    );
    const result = await send({ account: userId, cursor, changes: batch.map((e) => e.change) });
    if (result.kind === "too_large" && batch.length > 1) {
      most = Math.floor(batch.length / 2);
      writeAttach({ ...mark, most });
      continue;
    }
    if (result.kind !== "ok") return result.kind;
    await applyServer(account, batch, result.response);
    onRefused(result.response.rejected.length);
    if (!result.response.hasMore && (await readOutbox(account, 1)).length === 0)
      return { ...mark, most };
  }
  return "failed";
}

// At launch, before any store opens: an attach the person confirmed and a stop cut short goes
// on. A mark whose local store is no longer the current one, and was not yet sent, is stale.
export async function resumeAttach(): Promise<AttachResult | null> {
  const mark = readAttach();
  if (mark === null) return null;
  if (!mark.sent && readLocalId() !== mark.local) {
    clearAttach();
    return null;
  }
  const local = await openAccountDb(mark.local, { local: true });
  const account = await openAccountDb(mark.account);
  try {
    return await runAttach({
      local,
      account,
      localId: mark.local,
      userId: mark.account,
      send: attachSend,
    });
  } finally {
    local.close();
    account.close();
  }
}

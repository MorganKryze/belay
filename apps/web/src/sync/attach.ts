import { fitBatch } from "@belay/shared/sync/batch";
import {
  changesFromRows,
  type Counts,
  countsOf,
  type Overlap,
  sidedOverlaps,
} from "@belay/shared/sync/export/changes";
import { MAX_CHANGES } from "@belay/shared/sync/limits";
import type { Change, SyncRequest } from "@belay/shared/sync/schema";
import { keptConsent } from "@/lib/consent";
import {
  type AttachMark,
  clearAttach,
  readAttach,
  readLocalId,
  type RefusedKey,
  writeAttach,
} from "@/lib/local-mode";
import { nativeSession, readInstance } from "@/lib/platform";
import { type AccountDb, applyServer, openAccountDb, readCursor } from "./db";
import { importChanges, readExportRows } from "./db-export";
import type { SendResult } from "./engine";

// The attach: this device's local records sent into the account just signed in, once the person
// has seen what goes. Loaded on demand, only when an attach is shown, started or resumed.
//
// The account's store is never written before the server has acknowledged: every run builds the
// changes again from the local rows and sends them in the server's batches. Sending twice is
// safe, the server's merge being idempotent (ids of their own, the later write wins). Once every
// batch is acknowledged, a pull fills the account's store, and only then, with nothing written
// meanwhile and nothing refused, is the local store erased.

type Send = (request: SyncRequest) => Promise<SendResult>;
type Refusal = Exclude<SendResult["kind"], "ok">;

// The one send that may leave while the store is local, to the sync route only.
const attachSend: Send = (request) =>
  import("./transport").then((m) => m.postSync(request, { attaching: true }));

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
  const now = new Date().toISOString();
  const { written } = await importChanges(account, changesFromRows(mine, now), { dry: true });
  return {
    counts: countsOf(mine),
    changes: written,
    overlaps: sidedOverlaps(theirs, mine, now).map((o) => ({
      ...o,
      kept: o.kept === "incoming" ? "local" : "account",
    })),
  };
}

// A server answering hasMore forever, or a proxy halving down to one change: the attach stops
// and a later run resumes it. A launch's resume takes fewer.
const MAX_ROUNDS = 1000;
const LAUNCH_ROUNDS = 20;
// Records written while the batches went out go in another pass; a few at most.
const MAX_PASSES = 5;

type Budget = { left: number };

// The account's rows, pulled to the end with no change in the request.
export async function pullAccount(
  account: AccountDb,
  userId: string,
  send: Send = attachSend,
  budget: Budget = { left: MAX_ROUNDS },
): Promise<Refusal | null> {
  while (budget.left-- > 0) {
    const result = await send({ account: userId, cursor: await readCursor(account), changes: [] });
    if (result.kind !== "ok") return result.kind;
    await applyServer(account, [], result.response);
    if (!result.response.hasMore) return null;
  }
  return "failed";
}

// The Health import's state goes with the records. The days written to Health Connect are the
// union of both sides', so none is written twice; any other key the account lacks is copied.
export async function moveHealthState(local: AccountDb, account: AccountDb): Promise<void> {
  const keys = (await local.getAllKeys("meta")).filter(
    (k): k is string => typeof k === "string" && k.startsWith("health."),
  );
  for (const key of keys) {
    const [mine, theirs] = [await local.get("meta", key), await account.get("meta", key)];
    if (key === "health.written" && isRecord(mine) && isRecord(theirs))
      await account.put("meta", { ...mine, ...theirs }, key);
    else if (theirs === undefined) await account.put("meta", mine, key);
  }
}
const isRecord = (v: unknown): v is Record<string, unknown> =>
  typeof v === "object" && v !== null && !Array.isArray(v);

// done: the local store is gone. stopped: offline or failed keep the mark for a resume; any other
// reason (consent, another account, a deleted one) drops it and everything stays local. refused:
// the server refused these changes; the local store stays until the person keeps them on this
// phone or abandons them (`abandonRefused`). busy: a session is open, nothing was sent.
export type AttachResult =
  | { kind: "done" }
  | { kind: "stopped"; reason: Refusal }
  | { kind: "refused"; refused: RefusedKey[] }
  | { kind: "busy" };

type Run = {
  local: AccountDb;
  account: AccountDb;
  localId: string;
  userId: string;
  send?: Send;
  rounds?: number;
};

// The person said « Envoyer ».
export function runAttach(run: Run): Promise<AttachResult> {
  return attach(run, false);
}

// The person confirmed « Abandonner ces saisies »: the changes the server refused are left out,
// and the finish goes on. A change refused for the first time still holds it.
export function abandonRefused(run: Run): Promise<AttachResult> {
  return attach(run, true);
}

async function attach(
  { local, account, localId, userId, send = attachSend, rounds = MAX_ROUNDS }: Run,
  abandoning: boolean,
): Promise<AttachResult> {
  // « Termine ta séance avant de connecter un serveur. »
  if ((await local.get("activeSession", "current")) !== undefined) return { kind: "busy" };
  const origin = readInstance();
  if (origin === null) return { kind: "stopped", reason: "failed" };
  const kept = readAttach();
  const same = kept !== null && kept.account === userId && kept.origin === origin;
  let mark: AttachMark = {
    account: userId,
    origin,
    batchSize: same ? kept.batchSize : MAX_CHANGES,
    state: "sending",
  };
  const left = abandoning && same ? (kept.refused ?? []) : [];
  const abandoned = new Set(left.map(refusedId));
  if (left.length > 0) mark = { ...mark, refused: left, abandoned: true };
  writeAttach(mark);
  const budget = { left: rounds };
  const stop = (reason: Refusal): AttachResult => {
    if (reason === "offline" || reason === "failed") writeAttach({ ...mark, state: reason });
    else clearAttach();
    return { kind: "stopped", reason };
  };

  for (let pass = 0; pass < MAX_PASSES; pass++) {
    const rows = await readExportRows(local);
    const sent = await sendAll(
      changesFromRows(rows, new Date().toISOString()),
      { userId, origin, cursor: await readCursor(account), send, budget },
      mark.batchSize,
      (batchSize) => {
        mark = { ...mark, batchSize };
        writeAttach(mark);
      },
    );
    if (typeof sent === "string") return stop(sent);
    const refused = sent.filter((r) => !abandoned.has(refusedId(r)));
    if (refused.length > 0) {
      writeAttach({ ...mark, state: "refused", refused });
      return { kind: "refused", refused };
    }
    const pulled = await pullAccount(account, userId, send, budget);
    if (pulled !== null) return stop(pulled);
    // A record written while the batches went out goes in another pass, never lost.
    if (JSON.stringify(await readExportRows(local)) !== JSON.stringify(rows)) continue;
    await moveHealthState(local, account);
    local.close();
    await (await import("./local-account")).forgetAttached(localId);
    clearAttach();
    return { kind: "done" };
  }
  return stop("failed");
}

const refusedId = (r: RefusedKey) => `${r.kind}|${r.key}|${r.field ?? ""}`;
function refusedKey(change: Change, reason: string): RefusedKey {
  const c = change as Record<string, unknown>;
  const key = [c.id, c.supplementId, c.date].filter((v) => typeof v === "string").join("/");
  return { kind: change.kind, key, ...(typeof c.field === "string" && { field: c.field }), reason };
}

// The changes, oldest first, in batches the server takes; a 413 halves the batch, and the
// halving is kept in the mark for a resume. The rows each answer carries are left for the pull.
// A request goes to the instance the mark names, or not at all: another one drops the attach.
async function sendAll(
  changes: Change[],
  to: { userId: string; origin: string; cursor: string; send: Send; budget: Budget },
  batchSize: number,
  halved: (batchSize: number) => void,
): Promise<RefusedKey[] | Refusal> {
  let most = batchSize;
  let cursor = to.cursor;
  let at = 0;
  const refused: RefusedKey[] = [];
  while (at < changes.length) {
    if (to.budget.left-- <= 0) return "failed";
    if (readInstance() !== to.origin) return "expired";
    const batch = fitBatch(changes.slice(at), (c) => c, { account: to.userId, cursor }, most);
    const result = await to.send({ account: to.userId, cursor, changes: batch });
    if (result.kind === "too_large") {
      if (batch.length === 1) return "failed";
      most = Math.floor(batch.length / 2);
      halved(most);
      continue;
    }
    if (result.kind !== "ok") return result.kind;
    for (const { index, reason } of result.response.rejected) {
      const change = batch[index];
      if (change) refused.push(refusedKey(change, reason));
    }
    cursor = result.response.cursor;
    at += batch.length;
  }
  return refused;
}

// At launch, once the local store has opened: an attach a stop cut short goes on, only when it
// stopped offline or failing, on the same instance, with its token and this account's consent
// still kept. Otherwise nothing is sent on its own: the mark goes and everything stays local.
export async function resumeAttach(): Promise<AttachResult | null> {
  const mark = readAttach();
  if (mark === null) return null;
  if (mark.state !== "offline" && mark.state !== "failed") return null;
  const localId = readLocalId();
  const origin = readInstance();
  const fits =
    localId !== null &&
    origin === mark.origin &&
    (nativeSession()?.token(origin) ?? null) !== null &&
    keptConsent(origin)?.account === mark.account;
  if (!fits) {
    clearAttach();
    return null;
  }
  const local = await openAccountDb(localId, { local: true });
  const account = await openAccountDb(mark.account);
  try {
    return await runAttach({
      local,
      account,
      localId,
      userId: mark.account,
      rounds: LAUNCH_ROUNDS,
    });
  } finally {
    local.close();
    account.close();
  }
}

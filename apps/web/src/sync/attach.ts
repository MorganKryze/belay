import { newId } from "@belay/shared";
import { askVersionGap, type VersionGap } from "@/lib/contract";
import { fitBatch } from "@belay/shared/sync/batch";
import {
  changesFromRows,
  type Counts,
  countsOf,
  type ExportRows,
  type Overlap,
  sidedOverlaps,
} from "@belay/shared/sync/export/changes";
import { MAX_CHANGES } from "@belay/shared/sync/limits";
import type { Change, SyncRequest } from "@belay/shared/sync/schema";
import {
  ATTACH_KEY,
  type AttachMark,
  clearAttach,
  readAttach,
  readLocalId,
  attachSignedIn,
  forgetMarked,
  type RefusedKey,
  writeAttach as writeMark,
} from "@/lib/local-mode";
import { postConsent } from "@/lib/api";
import { forgetConsent, keepConsent, keptConsent } from "@/lib/consent";
import { attachFetch, nativeSession, readInstance } from "@/lib/platform";
import { type AccountDb, accountDbName, applyServer, openAccountDb, readCursor } from "./db";
import { importChanges, readExportRows, readExportState } from "./db-export";
import { readErased, readLastUser, wasErased, writeLastUser } from "./last-user";
import type { SendResult } from "./engine";
import { movedWeighing, movedWeighingKey, ownerOf } from "@/native/health-plan";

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
  import("./transport").then((m) => m.sendSync(request, (init) => attachFetch("/api/sync", init)));

// The account the sheet just signed in, asked while the store is still local.
export type Identity = { id: string; displayName: string };
export async function attachIdentity(): Promise<Identity | "unreached" | "refused"> {
  let res: Response;
  try {
    res = await attachFetch("/api/me");
  } catch {
    return "unreached";
  }
  if (!res.ok) return res.status >= 500 ? "unreached" : "refused";
  const body = (await res.json().catch(() => null)) as Partial<Identity> | null;
  if (typeof body?.id !== "string") return "unreached";
  return { id: body.id, displayName: typeof body.displayName === "string" ? body.displayName : "" };
}

// The tap given on the notice before this sign-in, claimed by this account and recorded by the
// server; the attach keeps it in its mark. No tap, or the server refusing it: null.
export async function recordAttachConsent(
  userId: string,
): Promise<{ version: number; at: string } | null> {
  const origin = readInstance();
  const kept = origin === null ? null : keptConsent(origin);
  if (origin === null || kept === null) return null;
  if (kept.account !== undefined && kept.account !== userId) {
    forgetConsent(origin);
    return null;
  }
  keepConsent(origin, kept.version, kept.at, userId);
  const recorded = await postConsent(kept, userId, attachFetch);
  forgetConsent(origin);
  return recorded === "recorded" ? { version: kept.version, at: kept.at } : null;
}

// What the preview shows: the local records as a person counts them, the changes that would
// reach the account, and each value both sides hold, with the side the sync's merge keeps.
export type AttachPlan = {
  counts: Counts;
  // What the account already holds, counted the same way.
  accountCounts: Counts;
  changes: number;
  overlaps: (Overlap & {
    kept: "local" | "account";
    local: unknown;
    account: unknown;
    // When each side's value was written, when its row says so.
    localAt: string | null;
    accountAt: string | null;
    label: Label;
  })[];
};

// What names a record to a person: its kind and what tells it apart (a day, a name, a set's
// exercise and number), never its id.
export type Label = {
  kind: string;
  date?: string;
  name?: string;
  code?: string;
  exerciseId?: string;
  n?: number;
};

// A change's kind, as the rows name their lists.
const ROWS_OF: Record<string, keyof ExportRows> = {
  weight: "weights",
  measure: "measures",
  intake: "intake",
  steps: "steps",
  profile: "profile",
  supplement: "supplements",
  supplementLog: "supplementLogs",
  annotation: "annotations",
  program: "programs",
  programSession: "programSessions",
  programSlot: "programSlots",
  activity: "activities",
  workout: "workouts",
  set: "sets",
};

const listOf = (rows: ExportRows, kind: keyof ExportRows) => {
  const v: unknown = rows[kind];
  return (Array.isArray(v) ? v : v ? [v] : []) as Record<string, unknown>[];
};
const str = (v: unknown) => (typeof v === "string" ? v : undefined);
const find = (rows: ExportRows, kind: keyof ExportRows, key: string) =>
  listOf(rows, kind).find((r) =>
    kind === "supplementLogs"
      ? `${str(r.supplementId)}/${str(r.date)}` === key
      : (r.id ?? r.date) === key,
  );

// `kind`: a change's kind (a refused change) or a list's (an overlap).
export function labelOf(rows: ExportRows, kind: string, key: string): Label {
  const list = ROWS_OF[kind] ?? (kind as keyof ExportRows);
  const row = list in rows ? find(rows, list, key) : undefined;
  const day = (v: unknown) => str(v)?.slice(0, 10);
  const shown = (l: Label) =>
    Object.fromEntries(Object.entries(l).filter(([, v]) => v !== undefined)) as Label;
  if (list === "sets") {
    const workout = row && find(rows, "workouts", str(row.workoutId) ?? "");
    return shown({
      kind: "sets",
      exerciseId: str(row?.exerciseId),
      n: typeof row?.position === "number" ? row.position + 1 : undefined,
      date: day(workout?.startedAt),
    });
  }
  if (list === "workouts")
    return shown({
      kind: list,
      code: str(row?.sessionCode),
      name: str(row?.sessionName),
      date: day(row?.startedAt),
    });
  if (list === "supplementLogs") {
    const [id = "", date] = key.split("/");
    return shown({ kind: list, name: str(find(rows, "supplements", id)?.name), date });
  }
  if (list === "programSlots" || list === "programSessions") {
    const program = row && find(rows, "programs", str(row.programId) ?? "");
    return shown({ kind: "programs", name: str(row?.name) ?? str(program?.name) });
  }
  return shown({
    kind: list,
    name: str(row?.name),
    date: day(row?.date) ?? day(key.match(/^\d{4}-\d\d-\d\d$/)?.[0]),
  });
}

// Reads only: nothing is written into either store, nothing is sent. The account's store has
// been pulled whole before (`pullAccount`), so its overlaps are the server's.
export async function planAttach(local: AccountDb, account: AccountDb): Promise<AttachPlan> {
  const [mine, theirs] = [await readExportRows(local), await readExportRows(account)];
  const now = new Date().toISOString();
  const { written } = await importChanges(account, changesFromRows(mine, now), { dry: true });
  return {
    counts: countsOf(mine),
    accountCounts: countsOf(theirs),
    changes: written,
    overlaps: sidedOverlaps(theirs, mine, now).map(({ hereAt, incomingAt, ...o }) => ({
      ...o,
      kept: o.kept === "incoming" ? "local" : "account",
      localAt: incomingAt,
      accountAt: hereAt,
      local: find(mine, o.kind, o.key)?.[o.field],
      account: find(theirs, o.kind, o.key)?.[o.field],
      label: labelOf(mine, o.kind, o.key),
    })),
  };
}

// The rows of a local store, to name the changes the server refused.
export async function labelsOf(local: AccountDb, refused: RefusedKey[]): Promise<Label[]> {
  const rows = await readExportRows(local);
  return refused.map((r) => labelOf(rows, r.kind, r.key));
}

// A server answering hasMore forever: the pull stops and a later run resumes it; a launch's
// resume takes fewer. A proxy refusing ever smaller batches: at most this many halvings.
const MAX_ROUNDS = 1000;
const LAUNCH_ROUNDS = 20;
const MAX_HALVINGS = 9;
// Records written while the batches went out go in another pass; a few at most.
const MAX_PASSES = 5;

// The account's rows, pulled to the end with no change in the request, from the instance stored
// when it began: another one stored meanwhile ends it.
export async function pullAccount(
  account: AccountDb,
  userId: string,
  send: Send = attachSend,
  rounds = MAX_ROUNDS,
): Promise<Refusal | null> {
  const origin = readInstance();
  for (let round = 0; round < rounds; round++) {
    if (readInstance() !== origin) return "expired";
    const result = await send({ account: userId, cursor: await readCursor(account), changes: [] });
    if (result.kind !== "ok") return result.kind;
    await applyServer(account, [], result.response);
    if (!result.response.hasMore) return null;
  }
  return "failed";
}

// The Health import's state goes with the records. The days written to Health Connect are the
// union of both sides', so none is written twice; any other key the account lacks is copied. A
// weigh-in's sample names its owner, the local one here: its entry moves under that owner, and
// the account's next run removes that sample before it writes the day under its own.
export async function moveHealthState(
  local: AccountDb,
  account: AccountDb,
  localId: string,
): Promise<void> {
  const keys = (await local.getAllKeys("meta")).filter(
    (k): k is string => typeof k === "string" && k.startsWith("health."),
  );
  for (const key of keys) {
    const theirs: unknown = await account.get("meta", key);
    let mine: unknown = await local.get("meta", key);
    if (key === "health.written" && isRecord(mine)) mine = ownedWeighIns(mine, ownerOf(localId));
    if (key === "health.written" && isRecord(mine) && isRecord(theirs))
      await account.put("meta", { ...mine, ...theirs }, key);
    else if (theirs === undefined) await account.put("meta", mine, key);
  }
}
function ownedWeighIns(written: Record<string, unknown>, owner: string) {
  return Object.fromEntries(
    Object.entries(written).map(([k, v]) => {
      const date = k.startsWith("belay-weighing-") && !movedWeighing(k) ? k.slice(15) : null;
      return [date === null ? k : movedWeighingKey(owner, date), v];
    }),
  );
}
const isRecord = (v: unknown): v is Record<string, unknown> =>
  typeof v === "object" && v !== null && !Array.isArray(v);

// done: the local store is gone. stopped: offline or failed keep the mark for a resume; any other
// reason (consent, another account, a deleted one) drops it and the store the preview pulled,
// and everything stays local. refused: the server refused these changes; the local store stays
// until the person keeps them on this phone or abandons them (`abandonRefused`). busy: a séance
// is open, and the attach waits for its end. held: a launch's resume found the instance on
// another contract version and sent nothing; the mark, the token and the store stay.
export type AttachResult =
  | { kind: "done" }
  | { kind: "held"; gap: VersionGap }
  | { kind: "stopped"; reason: Refusal }
  | { kind: "refused"; refused: RefusedKey[] }
  | { kind: "busy" };

// `seal`: called before the last read of the local rows; the screens close their connection to
// the local store, so nothing is written there until the erase, and it returns the unseal that
// gives them back their store. `consent`: what the server recorded before the pull, kept in the
// mark for a resume. The account store is closed by a stop that deletes it.
export type Run = {
  local: AccountDb;
  account: AccountDb;
  localId: string;
  userId: string;
  displayName?: string;
  consent?: { version: number; at: string };
  send?: Send;
  rounds?: number;
  seal?: () => Promise<() => void>;
  // Each acknowledged batch: the changes sent so far, out of this pass's.
  progress?: (sent: number, total: number) => void;
};

// The person said « Envoyer ».
export function runAttach(run: Run): Promise<AttachResult> {
  return locked(() => attach(run, false));
}

// The person confirmed « Abandonner ces saisies »: the changes the server refused are left out,
// and the finish goes on. A change refused for the first time, or written since, still holds it.
export function abandonRefused(run: Run): Promise<AttachResult> {
  return locked(() => attach(run, true));
}

// The session the sign-in opened on the instance, ended there, best-effort: the caller forgets
// the token either way. The answer's sign-out address is the browser's business, not the app's.
// Bounded: an instance that never answers holds nothing up.
const LOGOUT_MS = 5000;
export async function logoutAttach(): Promise<void> {
  try {
    // The server's cross-site guard reads a POST with no type as a form; the app's is JSON.
    await attachFetch("/auth/logout", {
      method: "POST",
      headers: { "content-type": "application/json" },
      body: "{}",
      signal: AbortSignal.timeout(LOGOUT_MS),
    });
  } catch {
    // Unreached: the token still goes.
  }
}

// The session an attach opened, ended at a launch that will not resume it: the logout leaves
// first, with the token, and is never waited for; then the token goes.
async function endAttachSession(): Promise<void> {
  void logoutAttach();
  const session = nativeSession();
  if (session !== null) await forgetMarked(() => session.forget()).catch(() => {});
}

// « Pas maintenant », or a preview left: no mark, and the store the preview pulled goes.
// The mark's instance first: the earlier address may be back already.
export async function cancelAttach(account: AccountDb, userId: string): Promise<void> {
  const origin = readAttach()?.origin ?? readInstance();
  account.close();
  if (origin === null) clearAttach();
  else await (await import("./local-account")).cancelAttach(userId, origin);
}

const STOPPED: readonly string[] = ["offline", "failed", "refused"];

// The account store the preview pulls into, opened once the mark says whether it was already on
// the device: a store the attach did not create is never deleted by its stop.
export async function openPreview(userId: string): Promise<AccountDb> {
  const origin = readInstance();
  if (origin !== null) {
    let kept = readAttach();
    // Another account's attach, stopped or previewed, goes first, with the store it pulled.
    if (kept !== null && (kept.account !== userId || kept.origin !== origin)) {
      await (await import("./local-account")).cancelAttach(kept.account, kept.origin, kept.run);
      kept = readAttach();
    }
    const same = kept !== null && kept.account === userId && kept.origin === origin ? kept : null;
    const name = accountDbName(userId);
    const pulled = same
      ? same.pulled === true
      : !(await indexedDB.databases()).some((d) => d.name === name);
    writeMark({
      ...(same ?? { account: userId, origin, batchSize: MAX_CHANGES }),
      // A stop waiting for a resume stays one; a run a kill cut is a preview again.
      state: same && STOPPED.includes(same.state) ? same.state : "preview",
      ...(pulled && { pulled: true }),
    });
  }
  return openAccountDb(userId);
}

// One attach at a time across the tabs, under the browser's lock where it has one.
function locked<T>(fn: () => Promise<T>): Promise<T> {
  const locks = typeof navigator === "undefined" ? undefined : navigator.locks;
  return locks ? locks.request("belay.attach", fn) : fn();
}

const noSeal = async () => () => {};

async function attach(
  {
    local,
    account,
    localId,
    userId,
    displayName,
    consent,
    send = attachSend,
    rounds = MAX_ROUNDS,
    seal = noSeal,
    progress,
  }: Run,
  abandoning: boolean,
): Promise<AttachResult> {
  const open = (await local.get("activeSession", "current")) !== undefined;
  const origin = readInstance();
  if (origin === null) return { kind: "stopped", reason: "failed" };
  const kept = readAttach();
  const same = kept !== null && kept.account === userId && kept.origin === origin;
  const recorded = consent ?? (same ? kept.consent : undefined);
  let mark: AttachMark = {
    account: userId,
    origin,
    batchSize: same ? kept.batchSize : MAX_CHANGES,
    state: "sending",
    ...(recorded && { consent: recorded }),
    ...(same && kept.pulled && { pulled: true }),
    run: newId(),
  };
  // After the first write, only while the mark is still this run's.
  const writeAttach = (next: AttachMark) => {
    if (readAttach()?.run === mark.run) writeMark(next);
  };
  const left = abandoning && same ? (kept.refused ?? []) : [];
  const abandoned = new Set(left.map(refusedId));
  if (left.length > 0) mark = { ...mark, refused: left, abandoned: true };
  // « Termine ta séance avant de connecter un serveur. »: the attach resumes at a launch after.
  if (open) {
    writeMark({ ...mark, state: "offline" });
    return { kind: "busy" };
  }
  writeMark(mark);
  const stop = async (reason: Refusal): Promise<AttachResult> => {
    if (reason === "offline" || reason === "failed") writeAttach({ ...mark, state: reason });
    else {
      account.close();
      await (await import("./local-account")).cancelAttach(userId, origin, mark.run);
    }
    return { kind: "stopped", reason };
  };

  for (let pass = 0; pass < MAX_PASSES; pass++) {
    const rows = await readExportRows(local);
    const sent = await sendAll(
      changesFromRows(rows, new Date().toISOString()),
      { userId, origin, cursor: await readCursor(account), send, progress },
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
    const pulled = await pullAccount(account, userId, send, rounds);
    if (pulled !== null) return stop(pulled);
    // Sealed: the screens hold no connection to the local store, so the rows read here, with the
    // séance in the same read, are the last ones until the erase.
    const unseal = await seal();
    // Whatever ends the sealed window but the erase, a throw included, gives the screens back.
    let erased = false;
    try {
      const last = await readExportState(local);
      if (last.open) {
        writeAttach({ ...mark, state: "offline" });
        return { kind: "busy" };
      }
      // A record written while the batches went out goes in another pass, never lost.
      if (JSON.stringify(last.rows) !== JSON.stringify(rows)) continue;
      await moveHealthState(local, account, localId);
      local.close();
      await (await import("./local-account")).forgetAttached(localId, mark.run);
      erased = true;
    } finally {
      if (!erased) unseal();
    }
    if (readAttach()?.run === mark.run) clearAttach();
    // Offline after this, the app opens the account, not the first screen.
    const known = readLastUser();
    writeLastUser({
      id: userId,
      displayName: displayName ?? (known?.id === userId ? known.displayName : ""),
    });
    return { kind: "done" };
  }
  return stop("failed");
}

const refusedId = (r: RefusedKey) => `${r.kind}|${r.key}|${r.field ?? ""}|${r.at}`;
function refusedKey(change: Change, reason: string): RefusedKey {
  const c = change as Record<string, unknown>;
  const key = [c.id, c.supplementId, c.date].filter((v) => typeof v === "string").join("/");
  return {
    kind: change.kind,
    key,
    ...(typeof c.field === "string" && { field: c.field }),
    at: change.at,
    reason,
  };
}

// The changes, oldest first, in batches the server takes: as many requests as batches. A 413
// halves the batch, at most MAX_HALVINGS times, and the halving is kept in the mark for a
// resume. The rows each answer carries are left for the pull. A request goes to the instance
// the mark names, or not at all: another one drops the attach.
async function sendAll(
  changes: Change[],
  to: {
    userId: string;
    origin: string;
    cursor: string;
    send: Send;
    progress?: (sent: number, total: number) => void;
  },
  batchSize: number,
  halved: (batchSize: number) => void,
): Promise<RefusedKey[] | Refusal> {
  let most = batchSize;
  let cursor = to.cursor;
  let at = 0;
  let halvings = 0;
  const refused: RefusedKey[] = [];
  while (at < changes.length) {
    if (readInstance() !== to.origin) return "expired";
    const batch = fitBatch(
      changes.slice(at, at + most),
      (c) => c,
      { account: to.userId, cursor },
      most,
    );
    const result = await to.send({ account: to.userId, cursor, changes: batch });
    if (result.kind === "too_large") {
      if (batch.length === 1 || ++halvings > MAX_HALVINGS) return "failed";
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
    to.progress?.(at, changes.length);
  }
  return refused;
}

// At launch, once the local store has opened: an attach a stop cut short goes on, only when it
// stopped offline or failing, on the same instance, with its token and the consent the server
// recorded. Otherwise nothing is sent on its own: the mark and the store the preview pulled go,
// and everything stays local.
export async function resumeAttach(seal?: () => Promise<() => void>): Promise<AttachResult | null> {
  const mark = readAttach();
  if (mark === null) return null;
  // A preview a kill cut short: nothing was sent, and the store it created goes.
  if (mark.state === "preview") {
    await (await import("./local-account")).cancelAttach(mark.account, mark.origin, mark.run);
    return null;
  }
  // A run a kill cut (`sending`) goes on as after an offline stop: sending twice is safe.
  if (mark.state !== "offline" && mark.state !== "failed" && mark.state !== "sending") return null;
  const raw = localStorage.getItem(ATTACH_KEY);
  const localId = readLocalId();
  const origin = readInstance();
  const fits =
    localId !== null &&
    origin === mark.origin &&
    (nativeSession()?.token(origin) ?? null) !== null &&
    mark.consent !== undefined;
  // The session goes with the attach, on its own instance only: another one's token, or a
  // sign-in just made for a new attach, is not this one's.
  const ours = origin === mark.origin && !attachSignedIn(origin);
  // A kill after the local erase began: the account already holds everything, so the attach is
  // done; its session and store (with the Health state moved into it) stay.
  if (localId === null && readErased()?.attached === true) {
    if (readAttach()?.run === mark.run) clearAttach();
    return null;
  }
  if (!fits) {
    await (await import("./local-account")).cancelAttach(mark.account, mark.origin, mark.run);
    if (ours) await endAttachSession();
    return null;
  }
  // An instance of another contract version gets nothing: the mark, the token and the store stay,
  // and a launch after the update resumes. One that does not answer goes on, the run handles it.
  const gap = await askVersionGap(origin);
  if (gap === "instance-behind" || gap === "instance-ahead") return { kind: "held", gap };
  // Under the lock first: another tab's run may have finished meanwhile, and an erased local
  // store, or one no longer kept, never opens again (opening it would bring it back empty).
  // Cleared or replaced meanwhile (an erase, another run): its first write would bring it back.
  const result = await locked(async (): Promise<AttachResult | null> => {
    if (localStorage.getItem(ATTACH_KEY) !== raw) return null;
    if (readLocalId() !== localId || wasErased(localId)) return null;
    const local = await openAccountDb(localId, { local: true });
    const account = await openAccountDb(mark.account);
    const run: Run = {
      local,
      account,
      localId,
      userId: mark.account,
      rounds: LAUNCH_ROUNDS,
      ...(seal && { seal }),
    };
    try {
      return await attach(run, mark.abandoned === true);
    } finally {
      local.close();
      account.close();
    }
  });
  // No resume will need the session: a refusal keeps its mark, so local Réglages shows it.
  if (
    ours &&
    (result?.kind === "refused" ||
      (result?.kind === "stopped" && !["offline", "failed"].includes(result.reason)))
  )
    await endAttachSession();
  return result;
}

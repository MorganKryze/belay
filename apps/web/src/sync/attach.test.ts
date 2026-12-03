import { changesFromRows } from "@belay/shared/sync/export/changes";
import type { Change, SyncRequest } from "@belay/shared/sync/schema";
import { sessionByCode, starterProgram } from "@belay/shared/training/program";
import { seedId } from "@belay/shared/training/stored-program";
import { IDBFactory } from "fake-indexeddb";
import { deleteDB } from "idb";
import { afterEach, beforeEach, describe, expect, it, vi } from "vitest";
import { type AttachMark, readAttach, tokenForgetPending } from "@/lib/local-mode";
import { markErased, readErased, readLastUser } from "./last-user";
import { setNativeSession } from "@/lib/platform";
import { answer } from "@/test/answer";
import {
  abandonRefused,
  cancelAttach,
  moveHealthState,
  openPreview,
  labelOf,
  labelsOf,
  planAttach,
  pullAccount,
  resumeAttach,
  runAttach,
  type Run,
} from "./attach";
import { type AccountDb, openAccountDb, readOutbox, readWeights, recordChanges } from "./db";
import { readExportRows } from "./db-export";
import type { SendResult } from "./engine";
import { movedWeighingKey, ownerOf, weighingKey } from "@/native/health-plan";

const T = (m: number) => new Date(Date.UTC(2026, 10, 20, 7, m)).toISOString();
const LOCAL = "local-1";
const USER = "user-a";
const X1 = "https://belay.example";
const W = "0199c3a2-7b1e-7cc0-8f3e-2d4b5a6c7d90";
const SET1 = "0199c3a2-7b1e-7cc0-8f3e-2d4b5a6c7d91";
const SUP = "0199c3a2-7b1e-7cc0-8f3e-2d4b5a6c7d93";
const A = seedId(1);
const PLAN = [...sessionByCode("A", starterProgram)!.slots];

const fixture: Change[] = [
  { kind: "weight", date: "2026-11-19", weightKg: 81, at: T(0) },
  { kind: "weight", date: "2026-11-20", weightKg: 80.4, at: T(1) },
  { kind: "measure", date: "2026-11-20", field: "waist", value: 85, at: T(3) },
  { kind: "steps", date: "2026-11-20", value: 9400, at: T(14) },
  { kind: "supplement", id: SUP, field: "name", value: "Créatine", at: T(9) },
  { kind: "programSession", id: A, field: "name", value: "Poussée", at: T(16) },
  {
    kind: "workout",
    id: W,
    field: "start",
    sessionCode: "A",
    sessionId: A,
    plan: PLAN,
    startedAt: T(30),
    at: T(30),
  },
  {
    kind: "set",
    id: SET1,
    workoutId: W,
    field: "create",
    slotIndex: 0,
    position: 3,
    exerciseId: PLAN[0]!.exerciseId,
    warmup: false,
    weightKg: 60,
    reps: 8,
    seconds: null,
    rir: 2,
    doneAt: T(35),
    at: T(35),
  },
  { kind: "workout", id: W, field: "ended", value: T(45), at: T(45) },
];

// A scripted instance: records each body, answers in turn from `script`, then a plain 200.
function instance(script: ((req: SyncRequest) => SendResult)[] = []) {
  const bodies: SyncRequest[] = [];
  let cursor = 0;
  const send = vi.fn(async (req: SyncRequest): Promise<SendResult> => {
    bodies.push(structuredClone(req));
    const next = script.shift();
    if (next) return next(req);
    return { kind: "ok", response: answer({ cursor: String(++cursor) }) };
  });
  const sent = () => bodies.flatMap((b) => b.changes);
  return { send, bodies, sent };
}

let local: AccountDb;
let account: AccountDb;
const exists = async (name: string) => (await indexedDB.databases()).some((d) => d.name === name);

beforeEach(async () => {
  indexedDB = new IDBFactory();
  localStorage.setItem("belay.localId", LOCAL);
  localStorage.setItem("belay.instance", X1);
  localStorage.setItem("belay.tools.v1", "{}");
  setNativeSession({ token: (o) => (o === X1 ? "t1" : null), forget: async () => {} });
  local = await openAccountDb(LOCAL, { local: true });
  account = await openAccountDb(USER);
  for (const change of fixture) await recordChanges(local, [change]);
});
afterEach(() => {
  local.close();
  account.close();
  localStorage.clear();
  vi.unstubAllGlobals();
});

const CONSENT = { version: 1, at: T(0) };
const run = (send: (r: SyncRequest) => Promise<SendResult>, more: Partial<Run> = {}) =>
  runAttach({ local, account, localId: LOCAL, userId: USER, send, consent: CONSENT, ...more });
const ACCOUNT_STORE = `belay.${USER}`;
// The account store as a preview finds it: none on the device yet, so the preview creates it.
async function previewed() {
  account.close();
  await deleteDB(ACCOUNT_STORE);
  account = await openPreview(USER);
}

describe("the attach's preview", () => {
  it("counts what goes and sends nothing, the local store and queue untouched", async () => {
    const server = instance();
    const before = await readExportRows(local);
    const plan = await planAttach(local, account);
    expect(plan.counts).toMatchObject({ sessions: 1, sets: 1, weighIns: 2, steps: 1 });
    expect(plan.changes).toBeGreaterThan(0);
    expect(server.send).not.toHaveBeenCalled();
    expect(await readExportRows(local)).toEqual(before);
    expect(await readOutbox(account)).toEqual([]);
    expect(readAttach()).toBeNull();
  });

  it("a scripted instance receives no change before the send: the pull asks with an empty list", async () => {
    const server = instance([
      () => ({ kind: "ok", response: answer({ cursor: "5", hasMore: true }) }),
    ]);
    await pullAccount(account, USER, server.send);
    await planAttach(local, account);
    expect(server.bodies.length).toBe(2);
    expect(server.sent()).toEqual([]);
  });

  it("lists the values on both sides with the later one kept, as the sync merges them", async () => {
    await recordChanges(account, [
      { kind: "weight", date: "2026-11-20", weightKg: 79.9, at: T(50) },
      { kind: "steps", date: "2026-11-20", value: 8000, at: T(2) },
    ]);
    const { overlaps } = await planAttach(local, account);
    expect(overlaps).toEqual(
      expect.arrayContaining([
        expect.objectContaining({ kind: "weights", key: "2026-11-20", kept: "account" }),
        expect.objectContaining({ kind: "steps", key: "2026-11-20", kept: "local" }),
      ]),
    );
  });
});

describe("what the preview and the refused list say", () => {
  it("counts the account's side too, and gives each overlap its values and its label", async () => {
    await recordChanges(account, [
      { kind: "weight", date: "2026-11-20", weightKg: 79.9, at: T(50) },
      { kind: "weight", date: "2026-11-02", weightKg: 82, at: T(50) },
    ]);
    const plan = await planAttach(local, account);
    expect(plan.accountCounts).toMatchObject({ weighIns: 2, sessions: 0 });
    expect(plan.overlaps).toContainEqual(
      expect.objectContaining({
        kind: "weights",
        local: 80.4,
        account: 79.9,
        label: { kind: "weights", date: "2026-11-20" },
      }),
    );
  });

  it("labels a refused set by its exercise, its number and its session's day", async () => {
    const rows = await readExportRows(local);
    expect(labelOf(rows, "set", SET1)).toEqual({
      kind: "sets",
      exerciseId: PLAN[0]!.exerciseId,
      n: 4,
      date: T(30).slice(0, 10),
    });
    expect(labelOf(rows, "workout", W)).toMatchObject({
      kind: "workouts",
      code: "A",
      date: T(30).slice(0, 10),
    });
    expect(labelOf(rows, "supplement", SUP)).toEqual({ kind: "supplements", name: "Créatine" });
    expect(labelOf(rows, "weight", "2026-11-19")).toEqual({ kind: "weights", date: "2026-11-19" });
  });

  it("names the refused changes from the local rows", async () => {
    const at = T(0);
    expect(
      await labelsOf(local, [
        { kind: "supplementLog", key: `${SUP}/2026-11-20`, at, reason: "x" },
        { kind: "programSession", key: A, at, reason: "x" },
        { kind: "measure", key: "2026-11-20", at, reason: "x" },
      ]),
    ).toEqual([
      { kind: "supplementLogs", name: "Créatine", date: "2026-11-20" },
      { kind: "programs", name: "Poussée" },
      { kind: "measures", date: "2026-11-20" },
    ]);
  });

  it("tells each acknowledged batch, out of every change to send", async () => {
    const seen: [number, number][] = [];
    for (let d = 0; d < 520; d++) {
      const date = new Date(Date.UTC(2024, 0, 1 + d)).toISOString().slice(0, 10);
      await recordChanges(local, [{ kind: "weight", date, weightKg: 80, at: T(0) }]);
    }
    const server = echoing();
    await run(server.send, { progress: (n, total) => seen.push([n, total]) });
    expect(seen.length).toBeGreaterThan(1);
    const total = seen[0]![1];
    expect(seen.at(-1)).toEqual([total, total]);
  });
});

// The server's side of a scripted instance: what it acknowledged, given back to the pull.
function echoing(script: ((req: SyncRequest) => SendResult | null)[] = []) {
  const server = instance();
  const kept: Change[] = [];
  server.send.mockImplementation(async (req) => {
    server.bodies.push(structuredClone(req));
    const scripted = script.shift()?.(req);
    if (scripted) return scripted;
    kept.push(...req.changes);
    const weights = kept.flatMap((c) =>
      c.kind === "weight" ? [{ date: c.date, weightKg: c.weightKg, at: c.at }] : [],
    );
    return {
      kind: "ok",
      response: answer({
        cursor: String(server.bodies.length),
        weights: req.changes.length ? [] : weights,
      }),
    };
  });
  return { ...server, kept };
}

describe("sending the local records into the account", () => {
  it("sends each local change once, fills the account from the server, then erases the local store only", async () => {
    const server = echoing();
    const changes = changesFromRows(await readExportRows(local), T(59));
    const result = await run(server.send);
    expect(result).toEqual({ kind: "done" });
    expect(server.kept).toHaveLength(changes.length);
    const each = server.kept.map((c) => JSON.stringify(c));
    expect(new Set(each).size).toBe(each.length);
    expect((await readWeights(account)).map((w) => w.date)).toEqual(["2026-11-19", "2026-11-20"]);
    expect(await readOutbox(account)).toEqual([]);
    expect(await exists("belay.local-1@local")).toBe(false);
    expect(localStorage.getItem("belay.localId")).toBeNull();
    expect(localStorage.getItem("belay.tools.v1")).toBeNull();
    expect(localStorage.getItem("belay.instance")).toBe(X1);
    expect(readAttach()).toBeNull();
    expect(readLastUser()?.id).toBe(USER);
  });

  it("the account holds the local session's effort", async () => {
    await recordChanges(local, [{ kind: "workout", id: W, field: "effort", value: 4, at: T(46) }]);
    const server = echoing();
    expect(await run(server.send)).toEqual({ kind: "done" });
    const efforts = server.kept.filter((c) => c.kind === "workout" && c.field === "effort");
    expect(efforts).toEqual([{ kind: "workout", id: W, field: "effort", value: 4, at: T(46) }]);
  });

  it("writes nothing into the account's store before the server has acknowledged", async () => {
    const server = instance([() => ({ kind: "offline" })]);
    expect(await run(server.send)).toEqual({ kind: "stopped", reason: "offline" });
    expect(await readOutbox(account)).toEqual([]);
    expect(await readWeights(account)).toEqual([]);
    expect(readAttach()).toMatchObject({ account: USER, origin: X1, state: "offline" });
  });

  it("a weight written after an offline stop reaches the server on resume", async () => {
    await run(instance([() => ({ kind: "offline" })]).send);
    await recordChanges(local, [{ kind: "weight", date: "2026-11-21", weightKg: 79, at: T(60) }]);
    const next = echoing();
    expect((await run(next.send)).kind).toBe("done");
    expect(next.kept).toContainEqual(expect.objectContaining({ date: "2026-11-21", weightKg: 79 }));
  });

  it("a record written while the batches went out is sent before the local store goes", async () => {
    let wrote = false;
    const server = echoing([
      () => {
        if (!wrote) {
          wrote = true;
          void recordChanges(local, [
            { kind: "weight", date: "2026-11-22", weightKg: 78, at: T(61) },
          ]);
        }
        return null;
      },
    ]);
    expect((await run(server.send)).kind).toBe("done");
    expect(server.kept).toContainEqual(expect.objectContaining({ date: "2026-11-22" }));
  });

  it("a stop on one account followed by an attach into another sends the local rows to the other", async () => {
    await run(instance([() => ({ kind: "offline" })]).send);
    const other = await openAccountDb("user-b");
    const server = echoing();
    try {
      const result = await runAttach({
        local,
        account: other,
        localId: LOCAL,
        userId: "user-b",
        send: server.send,
      });
      expect(result.kind).toBe("done");
    } finally {
      other.close();
    }
    expect(server.bodies.every((b) => b.account === "user-b")).toBe(true);
    expect(server.kept.filter((c) => c.kind === "weight")).toHaveLength(2);
  });

  it("halves a batch the instance finds too large, and keeps the halving across a stop", async () => {
    let kept: number | undefined;
    const server = instance([
      () => ({ kind: "too_large" }),
      () => {
        kept = readAttach()?.batchSize;
        return { kind: "offline" };
      },
    ]);
    await run(server.send);
    expect(kept).toBe(Math.floor(server.bodies[0]!.changes.length / 2));
    const first = server.bodies[0]!.changes.length;
    expect(server.bodies[1]!.changes.length).toBe(Math.floor(first / 2));
    expect(readAttach()?.batchSize).toBe(Math.floor(first / 2));
    const next = instance();
    await run(next.send);
    expect(next.bodies[0]!.changes.length).toBeLessThanOrEqual(Math.floor(first / 2));
  });

  it("sends in batches of at most the server's count", async () => {
    for (let d = 0; d < 520; d++) {
      const date = new Date(Date.UTC(2024, 0, 1 + d)).toISOString().slice(0, 10);
      await recordChanges(local, [{ kind: "weight", date, weightKg: 80, at: T(0) }]);
    }
    const server = echoing();
    expect((await run(server.send)).kind).toBe("done");
    expect(Math.max(...server.bodies.map((b) => b.changes.length))).toBeLessThanOrEqual(500);
    expect(server.kept.length).toBeGreaterThan(500);
  });

  it("a refused change keeps the local store and the record readable, and waits for the person", async () => {
    const refuse = (): SendResult => ({
      kind: "ok",
      response: answer({ rejected: [{ index: 0, reason: "unknown" }] }),
    });
    const server = instance([refuse]);
    const result = await run(server.send);
    expect(result).toMatchObject({
      kind: "refused",
      refused: [expect.objectContaining({ reason: "unknown" })],
    });
    expect(await exists("belay.local-1@local")).toBe(true);
    expect(localStorage.getItem("belay.localId")).toBe(LOCAL);
    expect((await readWeights(local)).length).toBe(2);
    expect(readAttach()).toMatchObject({ state: "refused", refused: [expect.anything()] });
    // Nothing resumes it at launch: only the person decides.
    local.close();
    account.close();
    const quiet = vi.fn();
    vi.stubGlobal("fetch", quiet);
    expect(await resumeAttach()).toBeNull();
    expect(quiet).not.toHaveBeenCalled();
    local = await openAccountDb(LOCAL, { local: true });
    account = await openAccountDb(USER);
    // « Abandonner ces saisies »: the same refusal again no longer holds the finish.
    const again = echoing([
      () => ({ kind: "ok", response: answer({ rejected: [{ index: 0, reason: "unknown" }] }) }),
    ]);
    expect(
      await abandonRefused({ local, account, localId: LOCAL, userId: USER, send: again.send }),
    ).toEqual({ kind: "done" });
    expect(await exists("belay.local-1@local")).toBe(false);
  });

  it.each([
    ["consent", { kind: "consent" } as const],
    ["another account (409)", { kind: "expired" } as const],
    ["a deleted account", { kind: "deleted" } as const],
  ])("stops on %s, keeps everything local and leaves no mark", async (_, refusal) => {
    await previewed();
    const server = instance([() => refusal]);
    expect(await run(server.send)).toEqual({ kind: "stopped", reason: refusal.kind });
    expect(localStorage.getItem("belay.localId")).toBe(LOCAL);
    expect(localStorage.getItem("belay.tools.v1")).toBe("{}");
    expect(await exists("belay.local-1@local")).toBe(true);
    expect((await readWeights(local)).length).toBe(2);
    expect(await exists(ACCOUNT_STORE)).toBe(false);
    expect(localStorage.getItem("belay.attach")).toBeNull();
  });

  it("a stop keeps an account store that holds unsent changes from an earlier sign-in", async () => {
    await recordChanges(account, [{ kind: "weight", date: "2026-10-01", weightKg: 82, at: T(0) }]);
    expect((await run(instance([() => ({ kind: "consent" })]).send)).kind).toBe("stopped");
    expect(await exists(ACCOUNT_STORE)).toBe(true);
  });

  it("« Pas maintenant » drops the store the preview pulled, and any mark", async () => {
    await previewed();
    await pullAccount(account, USER, instance().send);
    await run(instance([() => ({ kind: "offline" })]).send);
    await cancelAttach(account, USER);
    expect(await exists(ACCOUNT_STORE)).toBe(false);
    expect(localStorage.getItem("belay.attach")).toBeNull();
    expect(await exists("belay.local-1@local")).toBe(true);
  });

  it("an account store already on the device survives « Pas maintenant », a stop and the local erase", async () => {
    await pullAccount(account, USER, instance().send);
    account.close();
    account = await openPreview(USER);
    await cancelAttach(account, USER);
    expect(await exists(ACCOUNT_STORE)).toBe(true);
    account = await openPreview(USER);
    expect((await run(instance([() => ({ kind: "consent" })]).send)).kind).toBe("stopped");
    expect(await exists(ACCOUNT_STORE)).toBe(true);
    account = await openPreview(USER);
    await run(instance([() => ({ kind: "offline" })]).send);
    account.close();
    local.close();
    await (await import("./local-account")).forgetLocal(LOCAL);
    expect(await exists(ACCOUNT_STORE)).toBe(true);
    expect(localStorage.getItem("belay.attach")).toBeNull();
  });

  it("a preview killed before the attach leaves a mark the local erase finds, and its store goes", async () => {
    await previewed();
    await pullAccount(account, USER, instance().send);
    account.close();
    local.close();
    expect(readAttach()).toMatchObject({ state: "preview", pulled: true });
    await (await import("./local-account")).forgetLocal(LOCAL);
    expect(await exists(ACCOUNT_STORE)).toBe(false);
    expect(localStorage.getItem("belay.attach")).toBeNull();
  });

  it("the local store goes only after the account's pull has come to its end", async () => {
    const script = instance([
      () => ({ kind: "ok", response: answer({ cursor: "1" }) }),
      () => ({ kind: "ok", response: answer({ cursor: "2", hasMore: true }) }),
      () => ({ kind: "offline" }),
    ]);
    expect((await run(script.send)).kind).toBe("stopped");
    expect(await exists("belay.local-1@local")).toBe(true);
    expect(localStorage.getItem("belay.localId")).toBe(LOCAL);
  });

  it("refuses to start while a session is open on the phone", async () => {
    await local.put("activeSession", { workoutId: W } as never, "current");
    const server = instance();
    expect(await run(server.send)).toEqual({ kind: "busy" });
    expect(server.send).not.toHaveBeenCalled();
    // The resume comes at the next launch, as « Termine ta séance d’abord » says.
    expect(readAttach()).toMatchObject({ state: "offline", consent: CONSENT });
  });

  it("never replaces a value the account wrote later", async () => {
    await recordChanges(account, [
      { kind: "weight", date: "2026-11-20", weightKg: 79.9, at: T(50) },
    ]);
    await run(instance().send);
    const weights = await readWeights(account);
    expect(weights.find((w) => w.date === "2026-11-20")?.weightKg).toBe(79.9);
  });

  it("Health's state moves with it, the days written on both sides merged", async () => {
    await local.put("meta", { on: true }, "health.settings");
    await local.put("meta", { "2026-11-20": { at: T(0) } }, "health.written");
    await account.put("meta", { "2026-11-18": { at: T(1) } }, "health.written");
    await local.put("meta", "7", "cursor");
    await moveHealthState(local, account, LOCAL);
    expect(await account.get("meta", "health.settings")).toEqual({ on: true });
    expect(await account.get("meta", "health.written")).toEqual({
      "2026-11-18": { at: T(1) },
      "2026-11-20": { at: T(0) },
    });
    expect(await account.get("meta", "cursor")).toBeUndefined();
  });

  it("a weigh-in's entry moves under the local owner, a session's and the steps' stay as they are", async () => {
    const day = weighingKey("2026-11-20");
    await local.put(
      "meta",
      {
        [day]: { state: "weighing", version: 1, kg: 79 },
        "belay-session-w1": { state: "removed", version: 2 },
      },
      "health.written",
    );
    await local.put("meta", { "2026-11-20": 9000 }, "health.steps");
    await account.put(
      "meta",
      { [day]: { state: "weighing", version: 3, kg: 81 } },
      "health.written",
    );
    await moveHealthState(local, account, LOCAL);
    expect(await account.get("meta", "health.written")).toEqual({
      [day]: { state: "weighing", version: 3, kg: 81 },
      [movedWeighingKey(ownerOf(LOCAL), "2026-11-20")]: { state: "weighing", version: 1, kg: 79 },
      "belay-session-w1": { state: "removed", version: 2 },
    });
    expect(await account.get("meta", "health.steps")).toEqual({ "2026-11-20": 9000 });
  });
});

describe("a mark cleared while a run is in flight", () => {
  it("an erase of the local account during a run leaves no mark when the request comes back offline", async () => {
    const { forgetLocal } = await import("./local-account");
    const send = vi.fn(async (): Promise<SendResult> => {
      local.close();
      await forgetLocal(LOCAL);
      return { kind: "offline" };
    });
    expect(await run(send)).toEqual({ kind: "stopped", reason: "offline" });
    expect(localStorage.getItem("belay.attach")).toBeNull();
  });
});

describe("a mark another run wrote meanwhile", () => {
  const other = { account: "user-b", origin: X1, batchSize: 500, state: "preview", run: "other" };
  it("a stop that drops the attach leaves another run's mark alone", async () => {
    const send = vi.fn(async (): Promise<SendResult> => {
      localStorage.setItem("belay.attach", JSON.stringify(other));
      return { kind: "consent" };
    });
    await run(send);
    expect(readAttach()).toMatchObject({ run: "other" });
  });

  it("the finish leaves another run's mark alone", async () => {
    const seal = async () => {
      localStorage.setItem("belay.attach", JSON.stringify(other));
      return () => {};
    };
    expect(await run(echoing().send, { seal })).toEqual({ kind: "done" });
    expect(readAttach()).toMatchObject({ run: "other" });
  });
});

describe("the sealed finish", () => {
  it("a séance started just before the seal stops it as busy, keeps everything and unseals", async () => {
    const unseal = vi.fn();
    const seal = vi.fn(async () => {
      await local.put("activeSession", { workoutId: W } as never, "current");
      return unseal;
    });
    expect(await run(echoing().send, { seal })).toEqual({ kind: "busy" });
    expect(unseal).toHaveBeenCalledOnce();
    expect(await exists("belay.local-1@local")).toBe(true);
    expect(readAttach()).toMatchObject({ state: "offline" });
  });

  it("a record written up to the seal goes in another pass, after an unseal", async () => {
    const unseal = vi.fn();
    let first = true;
    const seal = vi.fn(async () => {
      if (first) {
        first = false;
        await recordChanges(local, [
          { kind: "weight", date: "2026-11-23", weightKg: 77, at: T(62) },
        ]);
      }
      return unseal;
    });
    const server = echoing();
    expect(await run(server.send, { seal })).toEqual({ kind: "done" });
    expect(seal).toHaveBeenCalledTimes(2);
    expect(unseal).toHaveBeenCalledOnce();
    expect(server.kept).toContainEqual(expect.objectContaining({ date: "2026-11-23" }));
  });

  it("a read that fails inside the seal still gives the screens their store back", async () => {
    const unseal = vi.fn();
    const seal = async () => {
      local.close();
      return unseal;
    };
    await expect(run(echoing().send, { seal })).rejects.toThrow();
    expect(unseal).toHaveBeenCalledOnce();
    expect(await exists("belay.local-1@local")).toBe(true);
  });

  it("Health's days written up to the seal reach the account", async () => {
    const seal = async () => {
      await local.put("meta", { "2026-11-24": { at: T(63) } }, "health.written");
      return () => {};
    };
    // Health's own key is no record: the rows stay the same and the finish goes on.
    expect(await run(echoing().send, { seal })).toEqual({ kind: "done" });
    expect(await account.get("meta", "health.written")).toEqual({ "2026-11-24": { at: T(63) } });
  });

  it("runs under the attach's own lock", async () => {
    const request = vi.fn((_: string, fn: () => Promise<unknown>) => fn());
    Object.defineProperty(navigator, "locks", { value: { request }, configurable: true });
    try {
      await run(echoing().send);
    } finally {
      Reflect.deleteProperty(navigator, "locks");
    }
    expect(request.mock.calls.map((c) => c[0])).toContain("belay.attach");
  });

  it("the pull stops once another instance is stored", async () => {
    let n = 0;
    const send = vi.fn(async (): Promise<SendResult> => {
      if (++n === 1) localStorage.setItem("belay.instance", "https://other.example");
      return { kind: "ok", response: answer({ hasMore: true }) };
    });
    expect(await pullAccount(account, USER, send)).toBe("expired");
    expect(send).toHaveBeenCalledOnce();
  });

  it("an abandoned change edited since is refused again, and holds the finish", async () => {
    const refuseFirst = (): SendResult => ({
      kind: "ok",
      response: answer({ rejected: [{ index: 0, reason: "unknown" }] }),
    });
    expect((await run(instance([refuseFirst]).send)).kind).toBe("refused");
    await recordChanges(local, [{ kind: "weight", date: "2026-11-19", weightKg: 83, at: T(70) }]);
    const again = await abandonRefused({
      local,
      account,
      localId: LOCAL,
      userId: USER,
      send: instance([refuseFirst]).send,
    });
    expect(again.kind).toBe("refused");
    expect(await exists("belay.local-1@local")).toBe(true);
  });
});

describe("a second preview", () => {
  it("after a stop, counts the same local records as the first", async () => {
    const first = await planAttach(local, account);
    await run(instance([() => ({ kind: "offline" })]).send);
    expect(await planAttach(local, account)).toEqual(first);
  });
});

describe("the launch's resume", () => {
  const stopOffline = () => run(instance([() => ({ kind: "offline" })]).send);
  const closeBoth = () => {
    local.close();
    account.close();
  };
  const fetched = () => {
    const spy = vi.fn(async () => new Response("{}", { status: 500 }));
    vi.stubGlobal("fetch", spy);
    return spy;
  };

  const synced = (spy: ReturnType<typeof vi.fn>) =>
    spy.mock.calls.filter(([url]) => String(url).endsWith("/api/sync")).length;
  const loggedOut = (spy: ReturnType<typeof vi.fn>) =>
    spy.mock.calls.filter(
      ([url, init]) => String(url).endsWith("/auth/logout") && init?.method === "POST",
    );
  const forgetting = () => {
    const forget = vi.fn(async () => {});
    setNativeSession({ token: (o) => (o === X1 ? "t1" : null), forget });
    return forget;
  };
  const answering = (sync: () => Response) => {
    const spy = vi.fn(async (url: unknown, init?: RequestInit) =>
      String(url).endsWith("/auth/logout") && init?.method === "POST"
        ? new Response(null, { status: 204 })
        : String(url).endsWith("/api/sync")
          ? sync()
          : new Response(null, { status: 404 }),
    );
    vi.stubGlobal("fetch", spy);
    return spy;
  };

  it("with no consent recorded, the launch ends the session: a bounded logout, the token forgotten", async () => {
    await stopOffline();
    closeBoth();
    const mark: Partial<AttachMark> = { ...readAttach()! };
    delete mark.consent;
    localStorage.setItem("belay.attach", JSON.stringify(mark));
    const forget = forgetting();
    const spy = answering(() => new Response("{}", { status: 500 }));
    expect(await resumeAttach()).toBeNull();
    const logout = loggedOut(spy);
    expect(logout).toHaveLength(1);
    expect(logout[0]![1]?.signal).toBeInstanceOf(AbortSignal);
    expect(forget).toHaveBeenCalledOnce();
    expect(synced(spy)).toBe(0);
  });

  it("a logout that never answers still lets the launch forget the token", async () => {
    await stopOffline();
    closeBoth();
    const mark: Partial<AttachMark> = { ...readAttach()! };
    delete mark.consent;
    localStorage.setItem("belay.attach", JSON.stringify(mark));
    const forget = forgetting();
    vi.stubGlobal(
      "fetch",
      vi.fn(() => new Promise<Response>(() => {})),
    );
    expect(await resumeAttach()).toBeNull();
    expect(forget).toHaveBeenCalledOnce();
  });

  it("a token clear that fails stays marked, so the next launch clears it again", async () => {
    await stopOffline();
    closeBoth();
    const mark: Partial<AttachMark> = { ...readAttach()! };
    delete mark.consent;
    localStorage.setItem("belay.attach", JSON.stringify(mark));
    setNativeSession({
      token: (o) => (o === X1 ? "t1" : null),
      forget: () => Promise.reject(new Error("keystore")),
    });
    answering(() => new Response("{}", { status: 500 }));
    expect(await resumeAttach()).toBeNull();
    expect(tokenForgetPending()).toBe(true);
  });

  it("a token clear that lands leaves no mark behind", async () => {
    await stopOffline();
    closeBoth();
    const mark: Partial<AttachMark> = { ...readAttach()! };
    delete mark.consent;
    localStorage.setItem("belay.attach", JSON.stringify(mark));
    forgetting();
    answering(() => new Response("{}", { status: 500 }));
    expect(await resumeAttach()).toBeNull();
    expect(tokenForgetPending()).toBe(false);
  });

  it("a kill after the local erase began keeps the session and the account store, and clears the mark", async () => {
    await pullAccount(account, USER, instance().send);
    await stopOffline();
    closeBoth();
    localStorage.setItem("belay.attach", JSON.stringify({ ...readAttach()!, pulled: true }));
    markErased(LOCAL, true);
    localStorage.removeItem("belay.localId");
    const forget = forgetting();
    const spy = answering(() => new Response("{}", { status: 500 }));
    expect(await resumeAttach()).toBeNull();
    expect(readAttach()).toBeNull();
    expect(forget).not.toHaveBeenCalled();
    expect(loggedOut(spy)).toHaveLength(0);
    expect(await exists(ACCOUNT_STORE)).toBe(true);
  });

  it("a kill while the local store is being deleted leaves no attach mark, so a later local resume keeps the account store", async () => {
    await pullAccount(account, USER, instance().send);
    await stopOffline();
    account.close();
    const run = readAttach()!.run;
    // The local store held open: its delete waits, as a kill would cut it.
    const forgetting = (await import("./local-account")).forgetAttached(LOCAL, run);
    await vi.waitFor(() => expect(readErased()?.attached).toBe(true));
    expect(readAttach()).toBeNull();
    local.close();
    await forgetting;
    localStorage.setItem("belay.localId", "local-2");
    expect(await resumeAttach()).toBeNull();
    expect(await exists(ACCOUNT_STORE)).toBe(true);
  });

  it("another instance stored since: its token is left alone and nothing goes to it", async () => {
    await stopOffline();
    closeBoth();
    localStorage.setItem("belay.instance", "https://other.example");
    const forget = vi.fn(async () => {});
    setNativeSession({ token: () => "t2", forget });
    const spy = fetched();
    expect(await resumeAttach()).toBeNull();
    expect(spy).not.toHaveBeenCalled();
    expect(forget).not.toHaveBeenCalled();
  });

  for (const [reason, status, error] of [
    ["consent", 403, "consent_required"],
    ["expired", 401, undefined],
  ] as const)
    it(`a launch resume stopped for ${reason} ends the session and drops the mark`, async () => {
      await stopOffline();
      closeBoth();
      const forget = forgetting();
      const spy = answering(() => new Response(JSON.stringify({ error }), { status }));
      expect(await resumeAttach()).toEqual({ kind: "stopped", reason });
      expect(loggedOut(spy)).toHaveLength(1);
      expect(forget).toHaveBeenCalledOnce();
      expect(readAttach()).toBeNull();
      local = await openAccountDb(LOCAL, { local: true });
      account = await openAccountDb(USER);
    });

  it("a launch resume the server refuses ends the session, and keeps the mark for local Réglages", async () => {
    await stopOffline();
    closeBoth();
    const forget = forgetting();
    const spy = answering(() => {
      return new Response(JSON.stringify(answer({ rejected: [{ index: 0, reason: "unknown" }] })), {
        status: 200,
      });
    });
    expect((await resumeAttach())?.kind).toBe("refused");
    expect(loggedOut(spy)).toHaveLength(1);
    expect(forget).toHaveBeenCalledOnce();
    // The next opening of local Réglages shows the refused screen from this mark.
    expect(readAttach()).toMatchObject({ state: "refused" });
    local = await openAccountDb(LOCAL, { local: true });
    account = await openAccountDb(USER);
  });

  it("a resume that raced another tab's finished resume never recreates the erased local store", async () => {
    await stopOffline();
    closeBoth();
    forgetting();
    // The other tab finishes while this one asks the instance's version: the local store goes.
    vi.stubGlobal(
      "fetch",
      vi.fn(async () => {
        await (await import("./local-account")).forgetAttached(LOCAL);
        return new Response(null, { status: 404 });
      }),
    );
    expect(await resumeAttach()).toBeNull();
    expect(await exists("belay.local-1@local")).toBe(false);
    local = await openAccountDb(LOCAL, { local: true });
    account = await openAccountDb(USER);
  });

  for (const [side, api] of [
    ["behind", 1],
    ["ahead", 3],
  ] as const)
    it(`a launch resume sends nothing to an instance ${side} and keeps the mark and the session`, async () => {
      await stopOffline();
      closeBoth();
      const forget = forgetting();
      const spy = vi.fn(async (url: unknown) =>
        String(url).endsWith("/api/instance")
          ? new Response(JSON.stringify({ api }), { status: 200 })
          : new Response("{}", { status: 500 }),
      );
      vi.stubGlobal("fetch", spy);
      expect(await resumeAttach()).toEqual({ kind: "held", gap: `instance-${side}` });
      expect(synced(spy)).toBe(0);
      expect(forget).not.toHaveBeenCalled();
      expect(readAttach()).toMatchObject({ state: "offline" });
      local = await openAccountDb(LOCAL, { local: true });
      account = await openAccountDb(USER);
    });

  it("an offline launch resume keeps the session for the next one", async () => {
    await stopOffline();
    closeBoth();
    const forget = forgetting();
    vi.stubGlobal(
      "fetch",
      vi.fn(async () => Promise.reject(new TypeError("offline"))),
    );
    expect(await resumeAttach()).toEqual({ kind: "stopped", reason: "offline" });
    expect(forget).not.toHaveBeenCalled();
    local = await openAccountDb(LOCAL, { local: true });
    account = await openAccountDb(USER);
  });

  it("after a 403 stop, a relaunch sends nothing and the mark is gone", async () => {
    await run(instance([() => ({ kind: "consent" })]).send);
    closeBoth();
    const spy = fetched();
    expect(await resumeAttach()).toBeNull();
    expect(spy).not.toHaveBeenCalled();
    expect(readAttach()).toBeNull();
  });

  it("after an offline stop then the local erase, no account store holds a queue", async () => {
    await previewed();
    await stopOffline();
    closeBoth();
    await (await import("./local-account")).forgetLocal(LOCAL);
    expect(localStorage.getItem("belay.attach")).toBeNull();
    expect(await exists(ACCOUNT_STORE)).toBe(false);
    const spy = fetched();
    expect(await resumeAttach()).toBeNull();
    expect(spy).not.toHaveBeenCalled();
    for (const { name } of await indexedDB.databases()) {
      const db = await openAccountDb(name!.slice("belay.".length).split("@")[0]!);
      try {
        expect(await readOutbox(db)).toEqual([]);
      } finally {
        db.close();
      }
    }
    expect(readAttach()).toBeNull();
  });

  it("a stop on one instance, then another instance stored: no store for it and no fetch", async () => {
    await stopOffline();
    closeBoth();
    localStorage.setItem("belay.instance", "https://other.example");
    setNativeSession({ token: () => "t1", forget: async () => {} });
    const spy = fetched();
    expect(await resumeAttach()).toBeNull();
    expect(spy).not.toHaveBeenCalled();
    expect(await exists(`belay.${USER}@https://other.example`)).toBe(false);
    expect(readAttach()).toBeNull();
  });

  it.each([
    ["no token", () => setNativeSession({ token: () => null, forget: async () => {} })],
    [
      "no consent the server recorded",
      () => {
        const mark: Partial<AttachMark> = { ...readAttach()! };
        delete mark.consent;
        localStorage.setItem("belay.attach", JSON.stringify(mark));
      },
    ],
  ])(
    "with %s, a relaunch sends nothing and drops the mark and the pulled store",
    async (_, change) => {
      await previewed();
      await stopOffline();
      closeBoth();
      change();
      const spy = fetched();
      expect(await resumeAttach()).toBeNull();
      expect(synced(spy)).toBe(0);
      expect(readAttach()).toBeNull();
      expect(await exists(ACCOUNT_STORE)).toBe(false);
    },
  );

  it("10,000 local weights reach the server in one resume", async () => {
    const many: Change[] = [];
    for (let d = 0; d < 10_000; d++) {
      const date = new Date(Date.UTC(1990, 0, 1 + d)).toISOString().slice(0, 10);
      many.push({ kind: "weight", date, weightKg: 80, at: T(0) });
    }
    await recordChanges(local, many);
    await stopOffline();
    closeBoth();
    const spy = vi.fn(async () => new Response(JSON.stringify(answer()), { status: 200 }));
    vi.stubGlobal("fetch", spy);
    expect(await resumeAttach()).toEqual({ kind: "done" });
    expect(spy.mock.calls.length).toBeGreaterThan(20);
    local = await openAccountDb(LOCAL, { local: true });
    account = await openAccountDb(USER);
  }, 60_000);

  it("a resume keeps an abandoned refusal abandoned", async () => {
    const refuseFirst = (): SendResult => ({
      kind: "ok",
      response: answer({ rejected: [{ index: 0, reason: "unknown" }] }),
    });
    await run(instance([refuseFirst]).send);
    await abandonRefused({
      local,
      account,
      localId: LOCAL,
      userId: USER,
      send: instance([() => ({ kind: "offline" })]).send,
    });
    expect(readAttach()).toMatchObject({ state: "offline", abandoned: true });
    closeBoth();
    const spy = vi.fn(async (_: unknown, init?: RequestInit) => {
      const body = JSON.parse(String(init?.body)) as SyncRequest;
      const rejected = body.changes.length ? [{ index: 0, reason: "unknown" as const }] : [];
      return new Response(JSON.stringify(answer({ rejected })), { status: 200 });
    });
    vi.stubGlobal("fetch", spy);
    expect(await resumeAttach()).toEqual({ kind: "done" });
    local = await openAccountDb(LOCAL, { local: true });
    account = await openAccountDb(USER);
  });

  it("an attach a kill cut while it ran resumes as after an offline stop", async () => {
    await stopOffline();
    localStorage.setItem("belay.attach", JSON.stringify({ ...readAttach()!, state: "sending" }));
    closeBoth();
    const spy = fetched();
    expect(await resumeAttach()).toEqual({ kind: "stopped", reason: "failed" });
    expect(spy).toHaveBeenCalled();
    local = await openAccountDb(LOCAL, { local: true });
    account = await openAccountDb(USER);
  });

  it("a preview opened over a run a kill cut reads as a preview", async () => {
    await stopOffline();
    localStorage.setItem("belay.attach", JSON.stringify({ ...readAttach()!, state: "sending" }));
    account.close();
    account = await openPreview(USER);
    expect(readAttach()).toMatchObject({ state: "preview" });
  });

  it("a mark cleared while the resume opens its stores is never written back", async () => {
    await stopOffline();
    closeBoth();
    setNativeSession({
      token: () => {
        localStorage.removeItem("belay.attach");
        return "t1";
      },
      forget: async () => {},
    });
    const spy = fetched();
    expect(await resumeAttach()).toBeNull();
    expect(synced(spy)).toBe(0);
    expect(localStorage.getItem("belay.attach")).toBeNull();
    local = await openAccountDb(LOCAL, { local: true });
    account = await openAccountDb(USER);
  });

  it("a preview for another account drops the stopped attach's mark and pulled store first", async () => {
    await previewed();
    await stopOffline();
    account.close();
    const other = await openPreview("user-b");
    other.close();
    expect(await exists(ACCOUNT_STORE)).toBe(false);
    expect(readAttach()).toMatchObject({ account: "user-b", state: "preview" });
    account = await openAccountDb(USER);
  });

  it("the launch cancels a preview a kill cut: no resume, no mark, no pulled store", async () => {
    await previewed();
    closeBoth();
    expect(readAttach()).toMatchObject({ state: "preview", pulled: true });
    const spy = fetched();
    expect(await resumeAttach()).toBeNull();
    expect(spy).not.toHaveBeenCalled();
    expect(readAttach()).toBeNull();
    expect(await exists(ACCOUNT_STORE)).toBe(false);
    local = await openAccountDb(LOCAL, { local: true });
    account = await openAccountDb(USER);
  });

  it("an offline stop resumes within a bounded number of rounds", async () => {
    await stopOffline();
    closeBoth();
    // An instance that always has more to give back.
    const spy = vi.fn(
      async () => new Response(JSON.stringify(answer({ hasMore: true })), { status: 200 }),
    );
    vi.stubGlobal("fetch", spy);
    expect(await resumeAttach()).toEqual({ kind: "stopped", reason: "failed" });
    expect(spy.mock.calls.length).toBeGreaterThan(1);
    // The version probe, one batch, then the pull's 20 rounds.
    expect(spy.mock.calls.length).toBeLessThanOrEqual(22);
    expect(readAttach()).toMatchObject({ state: "failed" });
    local = await openAccountDb(LOCAL, { local: true });
    account = await openAccountDb(USER);
  });
});

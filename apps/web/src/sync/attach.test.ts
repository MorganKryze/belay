import type { Change, SyncRequest } from "@belay/shared/sync/schema";
import { sessionByCode, starterProgram } from "@belay/shared/training/program";
import { seedId } from "@belay/shared/training/stored-program";
import { IDBFactory } from "fake-indexeddb";
import { afterEach, beforeEach, describe, expect, it, vi } from "vitest";
import { readAttach } from "@/lib/local-mode";
import { answer } from "@/test/answer";
import { moveHealthState, planAttach, pullAccount, runAttach } from "./attach";
import {
  type AccountDb,
  openAccountDb,
  readOutbox,
  readRejected,
  readWeights,
  recordChanges,
} from "./db";
import { readExportRows } from "./db-export";
import type { SendResult } from "./engine";

const T = (m: number) => new Date(Date.UTC(2026, 10, 20, 7, m)).toISOString();
const LOCAL = "local-1";
const USER = "user-a";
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
  localStorage.setItem("belay.instance", "https://belay.example");
  localStorage.setItem("belay.tools.v1", "{}");
  local = await openAccountDb(LOCAL, { local: true });
  account = await openAccountDb(USER);
  for (const change of fixture) await recordChanges(local, [change]);
});
afterEach(() => {
  local.close();
  account.close();
  localStorage.clear();
});

const run = (send: (r: SyncRequest) => Promise<SendResult>) =>
  runAttach({ local, account, localId: LOCAL, userId: USER, send });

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

describe("sending the local records into the account", () => {
  it("gives the account the same rows, sends each change once, then erases the local store only", async () => {
    const server = instance();
    const rows = await readExportRows(local);
    const { changes } = await planAttach(local, account);
    const result = await run(server.send);
    expect(result).toEqual({ kind: "done", refused: 0 });
    expect(await readExportRows(account)).toMatchObject({
      weights: rows.weights,
      workouts: rows.workouts,
      sets: rows.sets,
    });
    expect(server.sent()).toHaveLength(changes);
    const each = server.sent().map((c) => JSON.stringify(c));
    expect(new Set(each).size).toBe(each.length);
    expect(await exists("belay.local-1@local")).toBe(false);
    expect(localStorage.getItem("belay.localId")).toBeNull();
    expect(localStorage.getItem("belay.tools.v1")).toBeNull();
    expect(localStorage.getItem("belay.instance")).toBe("https://belay.example");
    expect(readAttach()).toBeNull();
  });

  it("resumes after a stop without sending a change twice", async () => {
    // Half the records land, then the network goes.
    const first = instance([
      () => ({ kind: "too_large" }),
      () => ({ kind: "ok", response: answer({ cursor: "1" }) }),
      () => ({ kind: "offline" }),
    ]);
    expect((await run(first.send)).kind).toBe("stopped");
    expect(readAttach()).toMatchObject({ local: LOCAL, account: USER });
    expect(await exists("belay.local-1@local")).toBe(true);
    const second = instance();
    expect((await run(second.send)).kind).toBe("done");
    const landed = first.bodies[1]!.changes;
    const all = [...landed, ...second.sent()].map((c) => JSON.stringify(c));
    expect(landed.length).toBeGreaterThan(0);
    expect(new Set(all).size).toBe(all.length);
    expect(all).toHaveLength(first.bodies[0]!.changes.length);
  });

  it("halves a batch the instance finds too large, and keeps the halving across a stop", async () => {
    const server = instance([() => ({ kind: "too_large" }), () => ({ kind: "offline" })]);
    await run(server.send);
    const first = server.bodies[0]!.changes.length;
    expect(server.bodies[1]!.changes.length).toBe(Math.floor(first / 2));
    const next = instance();
    await run(next.send);
    expect(next.bodies[0]!.changes.length).toBeLessThanOrEqual(Math.floor(first / 2));
  });

  it("a refused attached change lands in the refused list, is never sent again, and the attach ends", async () => {
    const server = instance([
      (req) => ({
        kind: "ok",
        response: answer({
          cursor: "1",
          rejected: req.changes.flatMap((c, index) =>
            c.kind === "workout" ? [{ index, reason: "unknown" as const }] : [],
          ),
        }),
      }),
    ]);
    expect(await run(server.send)).toMatchObject({ kind: "done" });
    const refused = await readRejected(account);
    expect(refused.length).toBeGreaterThan(0);
    expect(refused.every((r) => r.reason === "unknown")).toBe(true);
    expect(server.bodies).toHaveLength(1);
  });

  it.each([
    ["consent", { kind: "consent" } as const],
    ["another account (409)", { kind: "expired" } as const],
  ])("stops on %s and keeps everything local", async (_, refusal) => {
    const server = instance([() => refusal]);
    expect(await run(server.send)).toEqual({ kind: "stopped", reason: refusal.kind });
    expect(localStorage.getItem("belay.localId")).toBe(LOCAL);
    expect(localStorage.getItem("belay.tools.v1")).toBe("{}");
    expect(await exists("belay.local-1@local")).toBe(true);
    expect((await readWeights(local)).length).toBe(2);
  });

  it("the local store goes only after the account's first complete sync", async () => {
    const server = instance([
      () => ({ kind: "ok", response: answer({ cursor: "1", hasMore: true }) }),
      () => ({ kind: "offline" }),
    ]);
    expect((await run(server.send)).kind).toBe("stopped");
    expect(await exists("belay.local-1@local")).toBe(true);
    expect(localStorage.getItem("belay.localId")).toBe(LOCAL);
  });

  it("never replaces a value the account wrote later", async () => {
    await recordChanges(account, [
      { kind: "weight", date: "2026-11-20", weightKg: 79.9, at: T(50) },
    ]);
    await run(instance().send);
    const weights = await readWeights(account);
    expect(weights.find((w) => w.date === "2026-11-20")?.weightKg).toBe(79.9);
  });

  it("Health records move with it", async () => {
    await local.put("meta", { on: true }, "health.settings");
    await local.put("meta", ["2026-11-20"], "health.written");
    await local.put("meta", "7", "cursor");
    await moveHealthState(local, account);
    expect(await account.get("meta", "health.settings")).toEqual({ on: true });
    expect(await account.get("meta", "health.written")).toEqual(["2026-11-20"]);
    expect(await account.get("meta", "cursor")).toBeUndefined();
  });

  it("finishes an attach a kill cut after the send, keeping the instance", async () => {
    localStorage.setItem(
      "belay.attach",
      JSON.stringify({ local: LOCAL, account: USER, most: 500, sent: true }),
    );
    const server = instance();
    expect((await run(server.send)).kind).toBe("done");
    expect(server.sent()).toEqual([]);
    expect(await exists("belay.local-1@local")).toBe(false);
    expect(localStorage.getItem("belay.instance")).toBe("https://belay.example");
  });
});

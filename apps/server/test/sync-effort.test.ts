import { newId } from "@belay/shared";
import type { Change, SyncResponse } from "@belay/shared/sync/schema";
import { sessionByCode, starterProgram } from "@belay/shared/training/program";
import { eq, sql } from "drizzle-orm";
import { describe, expect, it } from "vitest";
import { createApp } from "../src/app";
import { oidcProvider } from "../src/auth/oidc";
import { hashToken, newSessionToken, SESSION_COOKIE } from "../src/auth/session";
import { loadConfig } from "../src/config";
import { upsertUser } from "../src/db/identity";
import { workouts } from "../src/db/schema";
import { testEnv } from "./config";
import { agree, appDb, createSession, testDb } from "./db";

const { db } = appDb();
const owner = testDb().db;
const cfg = loadConfig(testEnv({ OIDC_ISSUER: "http://localhost:1" }));
const app = createApp({ cfg, db, getOidc: oidcProvider(cfg.oidc) });

const AT = "2026-10-07T17:00:00.000Z";
const LATER = "2026-10-07T17:05:00.000Z";
const LATEST = "2026-10-07T17:10:00.000Z";
const PLAN = [...sessionByCode("A", starterProgram)!.slots];

async function signIn(sub: string) {
  const user = await upsertUser(db, { issuer: "https://idp.test", sub, displayName: sub });
  await agree(db, user);
  const token = newSessionToken();
  await createSession(db, hashToken(token, cfg.tokenHashKey), user, 30);
  const cookie = `${SESSION_COOKIE}=${token}`;
  const post = (cursor: string, changes: unknown[] = []) =>
    app.request("/api/sync", {
      method: "POST",
      headers: { "content-type": "application/json", cookie },
      body: JSON.stringify({ account: user, cursor, changes }),
    });
  const sync = async (cursor: string, changes: Change[] = []) => {
    const res = await post(cursor, changes);
    expect(res.status).toBe(200);
    return (await res.json()) as SyncResponse;
  };
  return { user, sync, post };
}

const start = (id: string): Change => ({
  kind: "workout",
  id,
  field: "start",
  sessionCode: "A",
  plan: PLAN,
  startedAt: AT,
  at: AT,
});
const effort = (id: string, value: number | null, at: string): Change => ({
  kind: "workout",
  id,
  field: "effort",
  value,
  at,
});

describe("a session's effort", () => {
  it("keeps the effort with its time, and the later write wins", async () => {
    const { sync } = await signIn("effort-later");
    const w = newId();
    await sync("0", [start(w), effort(w, 4, LATEST)]);
    const res = await sync("0", [effort(w, 2, LATER)]);
    expect(res.workouts[0]).toMatchObject({ id: w, effort: 4, effortAt: LATEST });
    const [row] = await owner.select().from(workouts).where(eq(workouts.id, w));
    expect(row).toMatchObject({ effort: 4 });
  });

  it("clears the effort with null, and a session never given one reads null", async () => {
    const { sync } = await signIn("effort-null");
    const [w, v] = [newId(), newId()];
    await sync("0", [start(w), start(v), effort(w, 3, LATER)]);
    const res = await sync("0", [effort(w, null, LATEST)]);
    const rows = Object.fromEntries(res.workouts.map((r) => [r.id, r]));
    expect(rows[w]).toMatchObject({ effort: null, effortAt: LATEST });
    expect(rows[v]).toMatchObject({ effort: null, effortAt: null });
  });

  it("refuses another account's effort and its clearing as unknown, the row unchanged", async () => {
    const a = await signIn("effort-owner");
    const b = await signIn("effort-stranger");
    const w = newId();
    await a.sync("0", [start(w), effort(w, 3, LATER)]);
    const res = await b.sync("0", [effort(w, 5, LATEST), effort(w, null, LATEST)]);
    expect(res.rejected).toEqual([
      { index: 0, reason: "unknown" },
      { index: 1, reason: "unknown" },
    ]);
    const [row] = await owner.select().from(workouts).where(eq(workouts.id, w));
    expect(row).toMatchObject({ effort: 3, effortAt: new Date(LATER) });
  });

  it.each([0, 6, 2.5, "3"])("refuses a floor of %s with 400 and writes nothing", async (value) => {
    const { post, sync } = await signIn(`effort-bad-${String(value)}`);
    const w = newId();
    await sync("0", [start(w)]);
    const res = await post("0", [{ kind: "workout", id: w, field: "effort", value, at: LATER }]);
    expect(res.status).toBe(400);
    const [row] = await owner.select().from(workouts).where(eq(workouts.id, w));
    expect(row).toMatchObject({ effort: null, effortAt: null });
  });

  it("refuses a floor off 1 to 5 in the database itself", async () => {
    const { sync, user } = await signIn("effort-check");
    const w = newId();
    await sync("0", [start(w)]);
    await expect(
      owner.execute(sql`UPDATE workouts SET effort = 6 WHERE id = ${w} AND user_id = ${user}`),
    ).rejects.toThrow();
  });
});

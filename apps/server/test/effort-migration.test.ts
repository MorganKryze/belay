import { cpSync, mkdtempSync, readFileSync, writeFileSync } from "node:fs";
import { tmpdir } from "node:os";
import { join } from "node:path";
import { newId } from "@belay/shared";
import { sessionByCode, starterProgram } from "@belay/shared/training/program";
import { sql } from "drizzle-orm";
import { describe, expect, inject, it } from "vitest";
import { connect, runMigrations } from "../src/db/client";
import { workouts } from "../src/db/schema";
import { testDb } from "./db";

// The owner arranges and reads rows; the database's own bounds are what is proven here.
const owner = testDb().db;
const issuer = "https://idp.test";
const PLAN = [...sessionByCode("B", starterProgram)!.slots];
const AT = "2026-12-01T10:00:00.000Z";
const checkViolation = { cause: { code: "23514" } };

// Every row of each table as text in a stable order, with its columns; the two columns the
// migration adds are left out of both, so the tables compare equal around it.
const ADDED = "'effort', 'effort_at'";
async function dump(conn: ReturnType<typeof connect>["db"], tables: readonly string[]) {
  const out: Record<string, unknown> = {};
  for (const table of tables) {
    const [rows] = await conn.execute<{ rows: string }>(
      sql`select coalesce(json_agg(r order by r), '[]')::text as rows
          from (select (to_jsonb(t) - array[${sql.raw(ADDED)}])::text as r from ${sql.identifier(table)} t) s`,
    );
    const columns = await conn.execute(
      sql`select column_name, data_type, is_nullable, column_default from information_schema.columns
          where table_schema = 'public' and table_name = ${table}
            and column_name not in (${sql.raw(ADDED)})
          order by ordinal_position`,
    );
    out[table] = { rows: rows!.rows, columns: [...columns] };
  }
  return out;
}

describe("migration 0011", () => {
  it("keeps every row of a database populated at 0010, with no effort", async () => {
    const upTo0010 = mkdtempSync(join(tmpdir(), "belay-0010-"));
    cpSync("drizzle", upTo0010, { recursive: true });
    const journalPath = join(upTo0010, "meta", "_journal.json");
    const journal = JSON.parse(readFileSync(journalPath, "utf8")) as { entries: { idx: number }[] };
    journal.entries = journal.entries.filter((e) => e.idx <= 10);
    writeFileSync(journalPath, JSON.stringify(journal));

    await owner.execute(sql`drop database if exists belay_0011`);
    await owner.execute(sql`create database belay_0011`);
    const url = new URL(inject("databaseUrl"));
    url.pathname = "/belay_0011";
    const fresh = connect(url.href);
    try {
      await runMigrations(fresh.db, upTo0010);
      const user = newId();
      const workout = newId();
      await fresh.db.execute(sql`insert into users (id, oidc_issuer, oidc_sub, display_name)
        values (${user}, ${issuer}, 'populated', 'P')`);
      await fresh.db
        .execute(sql`insert into workouts (id, user_id, session_code, plan, started_at, ended_at)
        values (${workout}, ${user}, 'B', ${JSON.stringify(PLAN)}::jsonb, ${AT}, ${AT})`);
      await fresh.db
        .execute(sql`insert into workout_sets (id, user_id, workout_id, slot_index, position, exercise_id, warmup, weight_kg, reps, done_at, fields_at)
        values (${newId()}, ${user}, ${workout}, 0, 0, 'ds:0025', false, 60, 5, ${AT}, ${AT})`);
      const tables = (
        await fresh.db.execute<{ tablename: string }>(
          sql`select tablename from pg_tables where schemaname = 'public' order by tablename`,
        )
      ).map((r) => r.tablename);
      const before = await dump(fresh.db, tables);

      await runMigrations(fresh.db, "drizzle");

      expect(await dump(fresh.db, tables)).toEqual(before);
      const rows = await fresh.db.execute(sql`select effort, effort_at from workouts`);
      expect([...rows]).toEqual([{ effort: null, effort_at: null }]);
      const columns = await fresh.db.execute(
        sql`select column_name, data_type, is_nullable, column_default
            from information_schema.columns
            where table_name = 'workouts' and column_name in ('effort', 'effort_at')
            order by column_name`,
      );
      expect([...columns]).toEqual([
        { column_name: "effort", data_type: "smallint", is_nullable: "YES", column_default: null },
        {
          column_name: "effort_at",
          data_type: "timestamp with time zone",
          is_nullable: "YES",
          column_default: null,
        },
      ]);
    } finally {
      await fresh.client.end();
      await owner.execute(sql`drop database if exists belay_0011`);
    }
  });

  it("refuses an effort off 1 to 5 in the database itself", async () => {
    const user = newId();
    await owner.execute(sql`insert into users (id, oidc_issuer, oidc_sub, display_name)
      values (${user}, ${issuer}, 'effort-check', 'P')`);
    const row = (effort: number | null) =>
      owner.insert(workouts).values({
        id: newId(),
        userId: user,
        sessionCode: "B",
        plan: PLAN,
        startedAt: new Date(AT),
        effort,
      });
    for (const bad of [0, 6, -1]) await expect(row(bad)).rejects.toMatchObject(checkViolation);
    for (const ok of [1, 5, null]) await row(ok);
  });
});

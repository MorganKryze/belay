import { STORED_BY_TABLE, STORED_DATA } from "@belay/shared/sync/stored";
import { sql } from "drizzle-orm";
import { describe, expect, it } from "vitest";
import { testDb } from "./db";

const { db } = testDb();

describe("what the privacy page says is stored", () => {
  it("names a kind of data for every table that holds an account's rows, and no other", async () => {
    // Read from the catalogue: a table added later with a user_id fails here until the page names it.
    const tables = (
      await db.execute<{ table_name: string }>(
        sql`select table_name from information_schema.columns
            where table_schema = 'public' and column_name = 'user_id'`,
      )
    ).map((r) => r.table_name);
    expect(Object.keys(STORED_BY_TABLE).sort()).toEqual([...tables, "users"].sort());
    for (const [table, kinds] of Object.entries(STORED_BY_TABLE)) {
      expect(kinds.length, table).toBeGreaterThan(0);
      for (const kind of kinds) expect(STORED_DATA, table).toContain(kind);
    }
    // Every kind the page lists stands for at least one table.
    expect(new Set(Object.values(STORED_BY_TABLE).flat())).toEqual(new Set(STORED_DATA));
  });
});

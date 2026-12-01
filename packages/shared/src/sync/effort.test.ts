import { describe, expect, it } from "vitest";
import { ChangeSchema, WorkoutRowSchema } from "./schema";
import { isValidChange } from "./valid";

const ID = "0190a000-0000-7000-8000-000000000001";
const AT = "2026-10-07T17:00:00.000Z";

describe("a session's effort in the contract", () => {
  it.each([1, 5, null])("takes a floor of %s", (value) => {
    const c = { kind: "workout", id: ID, field: "effort", value, at: AT };
    expect(ChangeSchema.safeParse(c).success).toBe(true);
    expect(isValidChange(c as never)).toBe(true);
  });
  it.each([0, 6, 2.5, "3"])("refuses a floor of %s", (value) => {
    const c = { kind: "workout", id: ID, field: "effort", value, at: AT };
    expect(ChangeSchema.safeParse(c).success).toBe(false);
    expect(isValidChange(c as never)).toBe(false);
  });
  it("reads an older server's row, which has no effort", () => {
    const row = {
      id: ID,
      sessionCode: "A",
      plan: [],
      planAt: null,
      startedAt: AT,
      startedAtAt: null,
      endedAt: null,
      endedAtAt: null,
      note: null,
      noteAt: null,
      exerciseNotes: {},
      exerciseNotesAt: null,
      removed: false,
      removedAt: null,
    };
    expect(WorkoutRowSchema.safeParse(row).success).toBe(true);
  });
});

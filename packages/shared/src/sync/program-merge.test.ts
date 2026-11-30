import { describe, expect, it } from "vitest";
import { SEED } from "../training/stored-program";
import {
  createdProgramRow,
  mergeProgramRow,
  programFieldAt,
  seedProgramRow,
} from "./program-merge";
import type { ProgramChange, ProgramSlotChange } from "./schema";

const ID = "01a2186a-db17-768d-9240-cf576e59974e";
const T1 = "2026-11-01T10:00:00.000Z";
const T2 = "2026-11-01T11:00:00.000Z";
const create = {
  kind: "program",
  id: ID,
  field: "create",
  name: "Force",
  schedule: null,
  at: T1,
} as unknown as ProgramChange;

describe("program merge", () => {
  it("creates a row with every field unwritten, a slot counting repetitions", () => {
    expect(createdProgramRow("program", { id: ID })).toEqual({
      id: ID,
      removed: false,
      nameAt: null,
      scheduleAt: null,
      removedAt: null,
    });
    expect(createdProgramRow("programSlot", { id: ID })).toMatchObject({
      measure: null,
      repsAt: null,
    });
  });

  it("reads a starting row from the seed, and nothing for another id", () => {
    const seeded = SEED.programs[0]!;
    expect(seedProgramRow("program", seeded.id)).toMatchObject({ id: seeded.id, nameAt: null });
    expect(seedProgramRow("program", ID)).toBeUndefined();
  });

  it("gives the time a change writes: a creation's own once its row is there", () => {
    const rename = { ...create, field: "name", value: "Autre", at: T2 } as unknown as ProgramChange;
    expect(programFieldAt(undefined, create)).toBeNull();
    expect(programFieldAt({ id: ID }, create)).toBe(T1);
    expect(programFieldAt({ id: ID, nameAt: T1 }, rename)).toBe(T1);
  });

  it("writes a creation once and a field with its time; a row held nowhere is kept", () => {
    const batch = new Set<string>();
    const row = mergeProgramRow(undefined, create, batch);
    expect(row).toMatchObject({ id: ID, name: "Force", nameAt: null });
    expect(mergeProgramRow(row as never, create, batch)).toBe("kept");
    const rename = { kind: "program", id: ID, field: "name", value: "Autre", at: T2 };
    expect(mergeProgramRow(row as never, rename as ProgramChange, batch)).toMatchObject({
      name: "Autre",
      nameAt: T2,
    });
    expect(mergeProgramRow(undefined, rename as ProgramChange, batch)).toBe("kept");
  });

  it("refuses warm-ups written for another measure than the slot's", () => {
    const slot = { ...SEED.slots[0]!, ...createdProgramRow("programSlot", SEED.slots[0]!) };
    const change = {
      kind: "programSlot",
      id: slot.id,
      field: "warmups",
      value: 1,
      measure: "seconds",
      at: T2,
    };
    expect(mergeProgramRow(slot as never, change as ProgramSlotChange, new Set())).toBeNull();
  });
});

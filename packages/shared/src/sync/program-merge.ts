// The program merge every copy of the store runs: the web's device store, and the vectors the
// phone checks its own against. Pure and Zod-free: each side keeps only its storage around it.
import { SEED, SLOT_FIELDS } from "../training/stored-program";
import { mergeSlotInBatch } from "./merge";
import type {
  ProgramChange,
  ProgramSessionChange,
  ProgramSlotChange,
  ProgramSlotRow,
} from "./schema";

export type ProgramKind = "program" | "programSession" | "programSlot";
export type AnyProgramChange = ProgramChange | ProgramSessionChange | ProgramSlotChange;
type Row = Record<string, unknown>;

// The fields each kind's changes write one at a time, each with its time (`${field}At`), the
// removal too.
export const PROGRAM_FIELDS: Record<ProgramKind, readonly string[]> = {
  program: ["name", "schedule"],
  programSession: ["name", "place"],
  programSlot: [...Object.keys(SLOT_FIELDS), "exercise", "rule", "position"],
};
const unwritten = (kind: ProgramKind) =>
  Object.fromEntries([...PROGRAM_FIELDS[kind], "removed"].map((f) => [`${f}At`, null]));

// A row as the server writes it at its creation or seeds it: every field unwritten until a change
// of its own, as a session's start; a slot with no measure counts repetitions.
export const createdProgramRow = (
  kind: ProgramKind,
  record: { id: string; measure?: "seconds" | null },
): Row => ({
  removed: false,
  ...record,
  ...unwritten(kind),
  ...(kind === "programSlot" && { measure: record.measure ?? null }),
});

// The starting program's row of that id, as the server seeds it; undefined for any other id.
export function seedProgramRow(kind: ProgramKind, id: string): Row | undefined {
  const seed = { program: SEED.programs, programSession: SEED.sessions, programSlot: SEED.slots };
  const record = (seed[kind] as readonly { id: string }[]).find((r) => r.id === id);
  return record && createdProgramRow(kind, record);
}

// The time of the field a change writes, as `row` holds it; null: never written. A creation's is
// its own time once the row is there: it is written once.
export function programFieldAt(row: Row | undefined, change: AnyProgramChange): string | null {
  if (change.field === "create") return row ? change.at : null;
  return (row?.[`${change.field}At`] as string | null | undefined) ?? null;
}

// A creation writes its row once; a field change writes its value and time, a slot's merged as on
// the server (mergeSlotInBatch). "kept": nothing written, the row holding a later time or the
// change already, or held nowhere. Null: the server refuses it, a rep range or warm-ups written
// for another measure than the slot's. No time is checked here but the slot merge's own.
export function mergeProgramRow(
  row: Row | undefined,
  change: AnyProgramChange,
  batch: Set<string>,
): Row | "kept" | null {
  const { kind, field, at, ...values } = change;
  let next: Row | null | undefined;
  if (field === "create") next = row ?? createdProgramRow(kind, values);
  else if (change.kind === "programSlot")
    next = row && (mergeSlotInBatch(row as ProgramSlotRow, change, batch) as Row | null);
  else
    next = row && {
      ...row,
      ...("value" in values ? { [field]: values.value } : values),
      [`${field}At`]: at,
    };
  if (next === null) return null;
  if (!next || next === row) return "kept";
  return next;
}

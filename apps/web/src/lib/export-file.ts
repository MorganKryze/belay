// The export file built from this device's store, offline, and a file taken back through the same
// merge as any edit: read whole and previewed first, then written in one transaction and queued.
import {
  changesFromRows,
  type Counts,
  countsOf,
  type Overlap,
  overlapCount,
} from "@belay/shared/sync/export/changes";
import {
  EXPORT_FORMAT,
  EXPORT_VERSION,
  type ExportFile,
  exportFileName,
  type ReadExport,
  readExportFile,
} from "@belay/shared/sync/export/format";
import type { Change } from "@belay/shared/sync/schema";
import { type AccountDb, importChanges, readExportRows, readExportState } from "@/sync/db";

export type BuiltExport = { name: string; text: string; behind: boolean; lastSync: string | null };

// `behind`: the file may miss what the server holds, changes still queued or no complete sync
// landed yet. A local store has no server to be behind.
export async function buildExport(
  db: AccountDb,
  {
    source,
    app,
    lang,
    now = new Date(),
  }: Pick<ExportFile, "source" | "app"> & { lang: "fr" | "en"; now?: Date },
): Promise<BuiltExport> {
  const { rows, queued, lastSync } = await readExportState(db);
  const file: ExportFile = {
    format: EXPORT_FORMAT,
    version: EXPORT_VERSION,
    exportedAt: now.toISOString(),
    app,
    source,
    lastSync,
    rows,
  };
  return {
    name: exportFileName(now, lang),
    text: JSON.stringify(file),
    behind: isBehind(source.kind, queued, lastSync),
    lastSync,
  };
}

const isBehind = (kind: ExportFile["source"]["kind"], queued: number, lastSync: string | null) =>
  kind === "instance" && (queued > 0 || lastSync === null);

// What Réglages says before the export, by the rule the file is built with, without reading
// every row.
export async function readFreshness(
  db: AccountDb,
  kind: ExportFile["source"]["kind"],
): Promise<{ behind: boolean; lastSync: string | null; queued: number }> {
  const tx = db.transaction(["outbox", "meta"]);
  const [queued, lastSync] = await Promise.all([
    tx.objectStore("outbox").count(),
    tx.objectStore("meta").get("lastSync") as Promise<string | undefined>,
  ]);
  return { behind: isBehind(kind, queued, lastSync ?? null), lastSync: lastSync ?? null, queued };
}

export type Preview =
  | {
      ok: true;
      counts: Counts;
      // What this device already holds, counted the same way.
      held: Counts;
      overlap: { count: number; values: Overlap[] };
      // Another account of this same instance wrote the file.
      otherAccount: boolean;
      // Sessions whose effort felt stays in the file: this app keeps none.
      efforts: number;
      // Changes the merge would refuse, left out of the import.
      refused: number;
      // The entries the import would write, as the queue counts them: 0, nothing new.
      entries: number;
      changes: Change[];
    }
  | Extract<ReadExport, { ok: false }>;

// Everything the confirmation shows, nothing written: the import is run and rolled back.
export async function previewImport(
  db: AccountDb,
  text: string,
  here: { origin?: string; account?: string; localId?: string },
  timeZone?: string,
): Promise<Preview> {
  const read = readExportFile(text, timeZone);
  if (!read.ok) return read;
  const { rows, source, exportedAt } = read.file;
  const changes = changesFromRows(rows, exportedAt);
  const { refused, entries } = await importChanges(db, changes, { dry: true });
  const current = await readExportRows(db);
  return {
    ok: true,
    counts: countsOf(rows),
    held: countsOf(current),
    overlap: overlapCount(current, rows),
    otherAccount:
      source.kind === "instance" &&
      here.account !== undefined &&
      source.origin === here.origin &&
      source.account !== here.account,
    efforts: (rows.efforts ?? []).filter((e) => e.floor !== null).length,
    refused,
    entries,
    changes,
  };
}

// The changes the preview showed, written as they are: no day is checked again against this
// device's date. The entries written come back, counted as the queue counts them.
export async function applyImport(db: AccountDb, changes: readonly Change[]): Promise<number> {
  return (await importChanges(db, changes)).entries;
}

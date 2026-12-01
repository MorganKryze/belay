// The export file built from this device's store, offline, and a file taken back through the same
// merge as any edit: read whole and previewed first, then written in one transaction and queued.
import {
  changesFromRows,
  type Counts,
  countsOf,
  type ExportRows,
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
import type { AccountDb } from "@/sync/db";
import type { TFunction } from "i18next";
import { type Imported, importChanges, readExportRows, readExportState } from "@/sync/db-export";

// How the file left this device: saved, or the save picker closed with nothing written.
export type Saved = "saved" | "cancelled";

// A browser downloads the file; the Android app, whose web view saves no download, hands it to the
// system's save picker and counts it only once the system says it is written. The plugin is
// loaded here, on the export, so the startup bundle carries none of it.
export async function saveExport(
  { name, text }: Pick<BuiltExport, "name" | "text">,
  android: boolean,
): Promise<Saved> {
  if (android) {
    const { BelayNative } = await import("@/native/plugin");
    const { saved } = await BelayNative.saveDocument({ name, mime: "application/json", text });
    return saved ? "saved" : "cancelled";
  }
  const url = URL.createObjectURL(new Blob([text], { type: "application/json" }));
  const link = document.createElement("a");
  link.href = url;
  link.download = name;
  link.click();
  setTimeout(() => URL.revokeObjectURL(url), 0);
  return "saved";
}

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
      // The sessions the import would give a floor to, as the dry run writes them.
      efforts: number;
      // Every change the import would queue, a cleared effort included.
      written: number;
      // Changes the merge would refuse, left out of the import.
      refused: number;
      // The entries the import would write, as the queue counts them: 0, nothing new.
      entries: number;
      changes: Change[];
    }
  | Extract<ReadExport, { ok: false }>;

// A row's key in its table: its id, or its day (with its supplement for a tick).
const keyOf = (row: object): string => {
  const r = row as { id?: string; supplementId?: string; date?: string };
  return r.id ?? `${r.supplementId ?? ""}|${r.date ?? ""}`;
};

// The file's rows this device already holds, by key, whatever their contents.
function presentIn(here: ExportRows, file: ExportRows): ExportRows {
  const out: Record<string, unknown> = { ...file };
  for (const [kind, list] of Object.entries(file)) {
    const mine = (here as Record<string, unknown>)[kind];
    if (!Array.isArray(list) || !Array.isArray(mine)) continue;
    const keys = new Set(mine.map((r: object) => keyOf(r)));
    out[kind] = list.filter((r: object) => keys.has(keyOf(r)));
  }
  return out as ExportRows;
}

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
  const { refused, entries, efforts, written } = await importChanges(db, changes, { dry: true });
  const current = await readExportRows(db);
  return {
    ok: true,
    counts: countsOf(rows),
    held: countsOf(presentIn(current, rows)),
    overlap: overlapCount(current, rows),
    otherAccount:
      source.kind === "instance" &&
      here.account !== undefined &&
      source.origin === here.origin &&
      source.account !== here.account,
    efforts,
    written,
    refused,
    entries,
    changes,
  };
}

// The changes the preview showed, written as they are: no day is checked again against this
// device's date. The entries written come back, counted as the queue counts them.
export async function applyImport(db: AccountDb, changes: readonly Change[]): Promise<Imported> {
  return importChanges(db, changes);
}

// What an import says it did: its entries, then its efforts; « 0 entry » when it did neither.
export function importedSentence(
  t: TFunction,
  { entries, efforts }: Pick<Imported, "entries" | "efforts">,
): string {
  return [
    entries > 0 || efforts === 0 ? t("settings.data.imported", { count: entries }) : "",
    efforts > 0 ? t("settings.data.importedEfforts", { count: efforts }) : "",
  ]
    .filter(Boolean)
    .join(" ");
}

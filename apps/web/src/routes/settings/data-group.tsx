import { useQuery, useQueryClient } from "@tanstack/react-query";
import { CircleAlert, Download, RefreshCw, TriangleAlert, Upload } from "lucide-react";
import { useEffect, useRef, useState } from "react";
import { useTranslation } from "react-i18next";
import type { Counts } from "@belay/shared/sync/export/changes";
import type { ExportFile } from "@belay/shared/sync/export/format";
import { GroupedList, RowButton } from "@/components/grouped-list";
import { Sheet } from "@/components/sheet";
import { Button } from "@/components/ui/button";
import { consentOrigin } from "@/lib/consent";
import {
  applyImport,
  buildExport,
  type Preview,
  previewImport,
  readFreshness,
  type Saved,
  saveExport,
} from "@/lib/export-file";
import { isNative, platformName } from "@/lib/platform";
import { APP_VERSION } from "@/lib/version";
import { type OpenAccount, usePending, useSyncStatus } from "@/sync/account";

const COUNTED = [
  "sessions",
  "sets",
  "activities",
  "weighIns",
  "measures",
  "intake",
  "steps",
  "supplements",
  "programs",
] as const satisfies readonly (keyof Counts)[];
// Counted in days rather than entries.
const DAYS = new Set<keyof Counts>(["intake", "steps"]);
const DAY = /^\d{4}-\d{2}-\d{2}$/;

// Where the file says it comes from: this device's local account by its id, or an instance's.
const sourceOf = (account: OpenAccount): ExportFile["source"] =>
  account.local
    ? { kind: "local", id: account.user.id }
    : {
        kind: "instance",
        origin: consentOrigin() ?? window.location.origin,
        account: account.user.id,
      };

// A file that could not be written, told apart from one that could not be built.
export class SaveFailed extends Error {}

// The export as Réglages offers it, also before an account is deleted: built from this device's
// store, then saved. Returns the file's name and whether it was saved.
export async function exportAccount(
  account: OpenAccount,
  lang: "fr" | "en",
): Promise<{ name: string; saved: Saved }> {
  const built = await buildExport(account.db, {
    source: sourceOf(account),
    app: { platform: platformName(), version: APP_VERSION },
    lang,
  });
  // The Android app's web view saves no download: the system's save picker takes the file.
  const android = platformName() === "android";
  try {
    return { name: built.name, saved: await saveExport(built, android) };
  } catch (error) {
    // A browser's download fails only while the file is still being made; the picker's write
    // fails on the system's side, and the person is told so.
    if (!android) throw error;
    console.error("export: not saved:", error instanceof Error ? error.name : "unknown");
    throw new SaveFailed();
  }
}

const looksDamaged = (text: string) => text.includes('"belay-export"');

type Ok = Extract<Preview, { ok: true }>;
type Chosen =
  | { kind: "preview"; preview: Ok; exportedAt: string; from: string | null }
  | { kind: "error"; message: string };

// Réglages › Données: one file of this device's data, made here even offline, and a file taken
// back through a preview first, then one write.
export function DataGroup({ account }: { account: OpenAccount }) {
  const { t, i18n } = useTranslation();
  const queryClient = useQueryClient();
  const lang = i18n.language === "en" ? "en" : "fr";
  const locale = lang === "fr" ? "fr-FR" : "en-GB";
  const longDate = (d: Date) =>
    new Intl.DateTimeFormat(locale, { day: "numeric", month: "long", year: "numeric" }).format(d);
  // « 15 h 40 » in French, as the app writes times of day there.
  const clock = (d: Date) =>
    lang === "fr"
      ? `${d.getHours()} h ${String(d.getMinutes()).padStart(2, "0")}`
      : new Intl.DateTimeFormat(locale, { hour: "numeric", minute: "2-digit" }).format(d);
  const userId = account.user.id;
  const native = isNative();
  const source = sourceOf(account);
  const pending = usePending(account).data?.total;
  // While a sync runs, its end decides: offering one then would only flash the row in and out.
  const syncing = useSyncStatus(account) === "syncing";
  const fresh = useQuery({
    queryKey: ["local", userId, "freshness"],
    queryFn: () => readFreshness(account.db, source.kind),
    networkMode: "always",
  }).data;

  const [busy, setBusy] = useState<"export" | "sync" | "read" | "import" | null>(null);
  const [status, setStatus] = useState("");
  const [alert, setAlert] = useState("");
  const [chosen, setChosen] = useState<Chosen | null>(null);
  const [open, setOpen] = useState(false);
  // A new pick mounts a new sheet, whose heading takes the focus.
  const [pick, setPick] = useState(0);
  const exportRef = useRef<HTMLButtonElement>(null);
  const statusRef = useRef<HTMLParagraphElement>(null);
  const fileRef = useRef<HTMLInputElement>(null);
  const focusStatus = useRef(false);
  const lastRead = useRef(0);
  const [focusExport, setFocusExport] = useState(false);
  useEffect(() => {
    if (focusExport && busy === null) {
      exportRef.current?.focus();
      setFocusExport(false);
    }
  }, [focusExport, busy]);

  const say = (text: string, failed = false) => {
    setStatus(failed ? "" : text);
    setAlert(failed ? text : "");
  };

  async function exportData() {
    setBusy("export");
    say(t("settings.data.exporting"));
    try {
      const { name, saved } = await exportAccount(account, lang);
      const shown = name.replace(/\.[^.]+$/, "");
      say(
        saved === "cancelled"
          ? t("settings.data.notSaved")
          : t(native ? "settings.data.saved" : "settings.data.downloaded", { name: shown }),
      );
    } catch (error) {
      say(
        t(error instanceof SaveFailed ? "settings.data.saveFailed" : "settings.data.exportFailed"),
        true,
      );
    } finally {
      setBusy(null);
    }
  }

  async function syncFirst() {
    setBusy("sync");
    say(t("settings.data.syncing"));
    await account.engine.sync();
    if (account.engine.status() === "idle") say(t("settings.data.synced"));
    else say(t("settings.data.syncFailed"), true);
    await queryClient.invalidateQueries({ queryKey: ["local", userId] });
    setBusy(null);
    setFocusExport(true);
  }

  async function read(file: File) {
    const mine = ++lastRead.current;
    setBusy("read");
    say("");
    let next: Chosen;
    try {
      const text = await file.text();
      const preview = await previewImport(account.db, text, {
        origin: source.kind === "instance" ? source.origin : undefined,
        account: userId,
      });
      if (preview.ok) {
        const meta = JSON.parse(text) as Pick<ExportFile, "exportedAt" | "source">;
        next = {
          kind: "preview",
          preview,
          exportedAt: meta.exportedAt,
          from: meta.source.kind === "instance" ? new URL(meta.source.origin).host : null,
        };
      } else {
        const message =
          preview.reason === "later_version"
            ? t("settings.data.laterVersion")
            : preview.reason === "refused"
              ? t(preview.date ? "settings.data.refusedOn" : "settings.data.refusedRow", {
                  what: t(`settings.data.rows.${preview.kind ?? "other"}`, {
                    defaultValue: t("settings.data.rows.other"),
                  }),
                  date: preview.date ? longDate(new Date(`${preview.date}T12:00:00`)) : "",
                })
              : looksDamaged(text)
                ? t("settings.data.damaged")
                : t("settings.data.notBelay");
        next = { kind: "error", message };
      }
    } catch {
      next = { kind: "error", message: t("settings.data.readFailed") };
    }
    if (mine !== lastRead.current) return;
    setBusy(null);
    setChosen(next);
    setPick((p) => p + 1);
    setOpen(true);
  }

  async function importData(preview: Ok) {
    setBusy("import");
    try {
      const entries = await applyImport(account.db, preview.changes);
      await queryClient.invalidateQueries({ queryKey: ["local", userId] });
      account.engine.schedule();
      const efforts = preview.efforts;
      say(
        [
          entries > 0 ? t("settings.data.imported", { count: entries }) : "",
          efforts > 0 ? t("settings.data.importedEfforts", { count: efforts }) : "",
        ]
          .filter(Boolean)
          .join(" "),
      );
      focusStatus.current = true;
    } catch {
      say(t("settings.data.importFailed"), true);
    } finally {
      setBusy(null);
    }
    setOpen(false);
  }

  const lastSync = fresh?.lastSync ? new Date(fresh.lastSync) : null;
  const footer =
    fresh === undefined
      ? undefined
      : fresh.behind || lastSync === null
        ? t("settings.data.behind", { date: longDate(new Date()) })
        : longDate(lastSync) === longDate(new Date())
          ? t("settings.data.freshToday", { time: clock(lastSync) })
          : t("settings.data.freshOn", { date: longDate(lastSync), time: clock(lastSync) });
  const ground = "w-fit bg-background";
  return (
    <>
      <GroupedList
        label={t("settings.data.title")}
        // Plain paper under the words: the wall's cracks keep clear of text, and this line
        // reaches the corner they are drawn in.
        footer={footer && <span className={`block ${ground}`}>{footer}</span>}
      >
        <RowButton
          ref={exportRef}
          icon={Download}
          label={t("settings.data.export")}
          sub={t("settings.data.exportSub")}
          disabled={busy !== null}
          aria-busy={busy === "export"}
          onClick={() => void exportData()}
        />
        {fresh?.behind && (!syncing || busy === "sync") && (
          <RowButton
            icon={RefreshCw}
            label={t("settings.data.syncFirst")}
            sub={
              pending
                ? t("settings.data.syncFirstPending", { count: pending })
                : t("settings.data.syncFirstNever")
            }
            disabled={busy !== null}
            aria-busy={busy === "sync"}
            onClick={() => void syncFirst()}
          />
        )}
        <RowButton
          icon={Upload}
          label={t("settings.data.import")}
          sub={t("settings.data.importSub")}
          disabled={busy !== null}
          aria-busy={busy === "read"}
          onClick={() => fileRef.current?.click()}
        />
      </GroupedList>
      <input
        ref={fileRef}
        type="file"
        accept=".json,application/json"
        hidden
        tabIndex={-1}
        onChange={(e) => {
          const file = e.target.files?.[0];
          e.target.value = "";
          if (file) void read(file);
        }}
      />
      {/* Both stay mounted, so what they are given is said: progress and results politely, a
          failure at once. */}
      <p
        ref={statusRef}
        tabIndex={-1}
        role="status"
        className={status ? `-mt-2 px-4 text-body outline-none ${ground}` : "sr-only"}
      >
        {status}
      </p>
      <p role="alert" className={alert ? `-mt-2 px-4 text-body ${ground}` : "sr-only"}>
        {alert}
      </p>
      {chosen && (
        <Sheet
          key={pick}
          title={t("settings.data.previewTitle")}
          open={open}
          onClose={() => {
            setChosen(null);
            if (focusStatus.current) {
              focusStatus.current = false;
              requestAnimationFrame(() => statusRef.current?.focus());
            }
          }}
        >
          {chosen.kind === "error" ? (
            <>
              <p role="alert" className="flex gap-2 rounded-group bg-track p-4 text-body">
                <CircleAlert aria-hidden className="mt-0.5 size-5 shrink-0 text-destructive" />
                <span>{chosen.message}</span>
              </p>
              <Button onClick={() => fileRef.current?.click()}>
                {t("settings.data.chooseAnother")}
              </Button>
            </>
          ) : (
            <ImportPreview
              chosen={chosen}
              longDate={longDate}
              busy={busy === "import"}
              onImport={() => void importData(chosen.preview)}
            />
          )}
        </Sheet>
      )}
    </>
  );
}

function ImportPreview({
  chosen,
  longDate,
  busy,
  onImport,
}: {
  chosen: Extract<Chosen, { kind: "preview" }>;
  longDate: (d: Date) => string;
  busy: boolean;
  onImport: () => void;
}) {
  const { t } = useTranslation();
  const { preview, from } = chosen;
  const date = longDate(new Date(chosen.exportedAt));
  const kinds = COUNTED.filter((k) => preview.counts[k] > 0);
  const note = "text-(length:--text-secondary) leading-(--text-secondary--line-height)";
  const amount = (k: keyof Counts, count: number) =>
    DAYS.has(k) ? t("settings.data.days", { count }) : String(count);
  // Another account's file imports: once that account is deleted its ids are free; while it
  // lives, the server refuses each change it still holds and Réglages lists them.
  const importable = preview.entries > 0 || preview.efforts > 0;
  // Nothing new only when the file brings something and this device has all of it.
  const nothingNew =
    preview.entries === 0 && preview.efforts === 0 && preview.refused === 0 && kinds.length > 0;
  return (
    <>
      <p className={`${note} text-muted-foreground`}>
        {from === null
          ? t("settings.data.fromLocal", { date })
          : t("settings.data.fromInstance", { date, host: from })}
      </p>
      {preview.otherAccount && (
        <div className="flex gap-2 rounded-group bg-track p-4 text-body">
          <TriangleAlert aria-hidden className="mt-0.5 size-5 shrink-0 text-destructive" />
          <div className="flex flex-col gap-1">
            <p>{t("settings.data.otherAccount")}</p>
            <p className={note}>{t("settings.data.otherAccountRefusals")}</p>
          </div>
        </div>
      )}
      {kinds.length === 0 ? (
        <p className="text-body">{t("settings.data.empty")}</p>
      ) : (
        <GroupedList label={t("settings.data.coming")}>
          {kinds.map((k) => (
            <div key={k} className="flex min-h-11 items-center justify-between gap-3 px-4 py-2">
              <span className="text-body">{t(`settings.data.kinds.${k}`)}</span>
              <span className="text-right text-body tabular-nums">
                {amount(k, preview.counts[k])}
                {preview.held[k] > 0 && (
                  <span className={`block text-muted-foreground ${note}`}>
                    {t("settings.data.held", { amount: amount(k, preview.held[k]) })}
                  </span>
                )}
              </span>
            </div>
          ))}
        </GroupedList>
      )}
      {preview.overlap.count > 0 ? (
        <details className="text-body">
          <summary className="flex min-h-11 cursor-pointer items-center">
            {t("settings.data.overlap", { count: preview.overlap.count })}
          </summary>
          <ul className={`flex flex-col gap-1 pb-2 ${note}`}>
            {preview.overlap.values.map((v) => (
              <li key={`${v.kind}|${v.key}|${v.field}`}>
                {DAY.test(v.key)
                  ? t("settings.data.valueOn", {
                      what: t(`settings.data.values.${v.kind}`),
                      date: longDate(new Date(`${v.key}T12:00:00`)),
                    })
                  : t(`settings.data.values.${v.kind}`)}
              </li>
            ))}
          </ul>
        </details>
      ) : (
        <p className="text-body">{t("settings.data.kept")}</p>
      )}
      {preview.efforts > 0 && (
        <p className={note}>{t("settings.data.efforts", { count: preview.efforts })}</p>
      )}
      {preview.refused > 0 && (
        <p className={note}>{t("settings.data.leftOut", { count: preview.refused })}</p>
      )}
      {nothingNew && <p className="text-body">{t("settings.data.nothingNew")}</p>}
      {importable && (
        <Button disabled={busy} aria-busy={busy} onClick={onImport}>
          {busy ? t("settings.data.importing") : t("settings.data.importConfirm")}
        </Button>
      )}
    </>
  );
}

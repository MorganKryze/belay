import { useQueryClient } from "@tanstack/react-query";
import { CircleAlert, Download, RefreshCw, TriangleAlert, Upload } from "lucide-react";
import { useEffect, useRef, useState } from "react";
import { useTranslation } from "react-i18next";
import type { Counts } from "@belay/shared/sync/export/changes";
import { GroupedList, RowButton } from "@/components/grouped-list";
import { Sheet } from "@/components/sheet";
import { Button } from "@/components/ui/button";
import { consentOrigin } from "@/lib/consent";
import type { Preview } from "@/lib/export-file";
import { isNative } from "@/lib/platform";
import { APP_VERSION } from "@/lib/version";
import { type OpenAccount, usePending } from "@/sync/account";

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

// When this device's last complete sync landed, kept across launches so an offline export can say
// how fresh it is. The engine tells it on each landing, or at once when one landed before this
// group mounted: then the time is the mount's, a little later than the landing itself.
const syncKey = (userId: string) => `belay.lastSync.${userId}`;

// The file leaves the device as a download in a browser. The Android app saves it through the
// system's save picker instead: that bridge replaces this one function.
function saveFile(name: string, text: string) {
  const url = URL.createObjectURL(new Blob([text], { type: "application/json" }));
  const link = document.createElement("a");
  link.href = url;
  link.download = name;
  link.click();
  setTimeout(() => URL.revokeObjectURL(url), 0);
}

// A text that does not read whole, or a Belay file whose contents do not fit: damaged, rather
// than someone else's file.
function looksDamaged(text: string): boolean {
  try {
    const data: unknown = JSON.parse(text);
    return typeof data === "object" && data !== null && "format" in data
      ? data.format === "belay-export"
      : false;
  } catch {
    return true;
  }
}

type Chosen =
  | {
      kind: "preview";
      preview: Extract<Preview, { ok: true }>;
      exportedAt: string;
      from: string | null;
    }
  | { kind: "error"; message: string };

// Réglages › Données: one file of this device's data, made here even offline, and a file taken
// back through a preview first, then one write.
export function DataGroup({ account }: { account: OpenAccount }) {
  const { t, i18n } = useTranslation();
  const queryClient = useQueryClient();
  const lang = i18n.language === "en" ? "en" : "fr";
  const longDate = (d: Date) =>
    new Intl.DateTimeFormat(lang === "fr" ? "fr-FR" : "en-GB", {
      day: "numeric",
      month: "long",
      year: "numeric",
    }).format(d);
  const userId = account.user.id;
  const pending = usePending(account).data?.total;
  const [lastSync, setLastSync] = useState<string | null>(() =>
    localStorage.getItem(syncKey(userId)),
  );
  useEffect(
    () =>
      account.engine.onLanded(() => {
        const at = new Date().toISOString();
        localStorage.setItem(syncKey(userId), at);
        setLastSync(at);
      }),
    [account.engine, userId],
  );
  const behind = lastSync === null || (pending ?? 0) > 0;

  const [busy, setBusy] = useState<"export" | "sync" | "import" | null>(null);
  const [said, setSaid] = useState<{ text: string; alert: boolean } | null>(null);
  const [chosen, setChosen] = useState<Chosen | null>(null);
  const [open, setOpen] = useState(false);
  const exportRef = useRef<HTMLButtonElement>(null);
  const saidRef = useRef<HTMLParagraphElement>(null);
  const fileRef = useRef<HTMLInputElement>(null);
  const focusSaid = useRef(false);
  const [focusExport, setFocusExport] = useState(false);
  useEffect(() => {
    if (focusExport && busy === null) {
      exportRef.current?.focus();
      setFocusExport(false);
    }
  }, [focusExport, busy]);
  // Loaded now, so the export works offline once Réglages has opened.
  useEffect(() => void import("@/lib/export-file"), []);

  const here = { origin: consentOrigin() ?? window.location.origin, account: userId };

  async function exportData() {
    setBusy("export");
    setSaid({ text: t("settings.data.exporting"), alert: false });
    try {
      const { buildExport } = await import("@/lib/export-file");
      const built = await buildExport(account.db, {
        source: { kind: "instance", ...here },
        // The iPhone app writes its own file natively: inside a native shell this is Android.
        app: { platform: isNative() ? "android" : "web", version: APP_VERSION },
        lastSync,
        lang,
      });
      saveFile(built.name, built.text);
      setSaid({ text: t("settings.data.exported"), alert: false });
    } catch {
      setSaid({ text: t("settings.data.exportFailed"), alert: true });
    } finally {
      setBusy(null);
    }
  }

  async function syncFirst() {
    setBusy("sync");
    setSaid({ text: t("settings.data.syncing"), alert: false });
    await account.engine.sync();
    const ok = account.engine.status() === "idle";
    setSaid(ok ? null : { text: t("settings.data.syncFailed"), alert: true });
    setBusy(null);
    setFocusExport(true);
  }

  async function read(file: File) {
    setSaid(null);
    const text = await file.text();
    const { previewImport } = await import("@/lib/export-file");
    const preview = await previewImport(account.db, text, here);
    if (preview.ok) {
      const meta = JSON.parse(text) as {
        exportedAt: string;
        source: { kind: "instance"; origin: string } | { kind: "local" };
      };
      setChosen({
        kind: "preview",
        preview,
        exportedAt: meta.exportedAt,
        from: meta.source.kind === "instance" ? new URL(meta.source.origin).host : null,
      });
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
      setChosen({ kind: "error", message });
    }
    setOpen(true);
  }

  async function importData(preview: Extract<Preview, { ok: true }>) {
    setBusy("import");
    try {
      const { applyImport } = await import("@/lib/export-file");
      const written = await applyImport(account.db, preview.changes);
      await queryClient.invalidateQueries({ queryKey: ["local", userId] });
      account.engine.schedule();
      setSaid({
        text:
          written === 0
            ? t("settings.data.nothingNew")
            : t("settings.data.imported", { count: written }),
        alert: false,
      });
    } catch {
      setSaid({ text: t("settings.data.importFailed"), alert: true });
    } finally {
      setBusy(null);
    }
    focusSaid.current = true;
    setOpen(false);
  }

  return (
    <>
      <GroupedList
        label={t("settings.data.title")}
        footer={
          // Plain paper under the words: the wall's cracks keep clear of text, and this line
          // reaches the corner they are drawn in.
          <span className="block bg-background">
            {behind
              ? t("settings.data.behind", { date: longDate(new Date()) })
              : t("settings.data.fresh")}
          </span>
        }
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
        {behind && (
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
      {/* Every step is said here: progress and results politely, a failure at once. */}
      <p
        ref={saidRef}
        tabIndex={-1}
        role={said?.alert ? "alert" : "status"}
        className={said ? "-mt-2 bg-background px-4 text-body outline-none" : "sr-only"}
      >
        {said?.text}
      </p>
      {chosen && (
        <Sheet
          title={t("settings.data.previewTitle")}
          open={open}
          onClose={() => {
            setChosen(null);
            if (focusSaid.current) {
              focusSaid.current = false;
              requestAnimationFrame(() => saidRef.current?.focus());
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
              date={longDate(new Date(chosen.exportedAt))}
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
  date,
  busy,
  onImport,
}: {
  chosen: Extract<Chosen, { kind: "preview" }>;
  date: string;
  busy: boolean;
  onImport: () => void;
}) {
  const { t } = useTranslation();
  const { preview, from } = chosen;
  const kinds = COUNTED.filter((k) => preview.counts[k] > 0);
  const note = "text-(length:--text-secondary) leading-(--text-secondary--line-height)";
  return (
    <>
      <p className={`${note} text-muted-foreground`}>
        {from === null
          ? t("settings.data.fromLocal", { date })
          : t("settings.data.fromInstance", { date, host: from })}
      </p>
      {preview.otherAccount && (
        <p className="flex gap-2 rounded-group bg-track p-4 text-body">
          <TriangleAlert aria-hidden className="mt-0.5 size-5 shrink-0 text-destructive" />
          <span>{t("settings.data.otherAccount")}</span>
        </p>
      )}
      {kinds.length === 0 ? (
        <p className="text-body">{t("settings.data.empty")}</p>
      ) : (
        <GroupedList label={t("settings.data.coming")}>
          {kinds.map((k) => (
            <div key={k} className="flex min-h-11 items-center justify-between gap-3 px-4 py-2">
              <span className="text-body">{t(`settings.data.kinds.${k}`)}</span>
              <span className="text-body text-muted-foreground tabular-nums">
                {DAYS.has(k)
                  ? t("settings.data.days", { count: preview.counts[k] })
                  : String(preview.counts[k])}
              </span>
            </div>
          ))}
        </GroupedList>
      )}
      <p className="text-body">
        {preview.overlap.count > 0
          ? t("settings.data.overlap", { count: preview.overlap.count })
          : t("settings.data.kept")}
      </p>
      {preview.efforts > 0 && (
        <p className={note}>{t("settings.data.efforts", { count: preview.efforts })}</p>
      )}
      {preview.refused > 0 && (
        <p className={note}>{t("settings.data.leftOut", { count: preview.refused })}</p>
      )}
      <Button disabled={busy} aria-busy={busy} onClick={onImport}>
        {busy ? t("settings.data.importing") : t("settings.data.importConfirm")}
      </Button>
    </>
  );
}

// « Envoyer tes données vers <instance> ? »: after the address, the notice and the sign-in from
// local Réglages, this phone's records are counted against the account's and sent only on
// « Envoyer ». « Pas maintenant » ends the session just opened, on the instance too, and the phone
// stays local, its earlier address back. A modal window over the app until it ends.
// Loaded on demand, only once such a sign-in has come back.
import "@/i18n/lazy";
import type { Counts } from "@belay/shared/sync/export/changes";
import { exerciseById } from "@belay/shared/exercises/catalog";
import { type KeyboardEvent, type ReactNode, useEffect, useRef, useState } from "react";
import { createPortal } from "react-dom";
import { useTranslation } from "react-i18next";
import {
  ArrowRightLeft,
  CalendarDays,
  Check,
  ChevronRight,
  Dumbbell,
  Footprints,
  ListOrdered,
  type LucideIcon,
  Mountain,
  Pill,
  Ruler,
  Scale,
  Undo2,
  Utensils,
  WifiOff,
} from "lucide-react";
import { ActionSheet } from "@/components/action-sheet";
import { type Domain, DomainTile } from "@/components/domain";
import { Button } from "@/components/ui/button";
import { formatWeekday, sessionTitle } from "@/lib/format";
import { attachBefore } from "@/lib/attach-marks";
import { clearAttachSignIn, forgetMarked, readLocalId, type RefusedKey } from "@/lib/local-mode";
import { forgetInstance, nativeSession, readInstance, writeInstance } from "@/lib/platform";
import { useToday } from "@/lib/today";
import { useAccount } from "@/sync/account";
import {
  abandonRefused,
  type AttachPlan,
  type AttachResult,
  attachIdentity,
  cancelAttach,
  type Label,
  labelsOf,
  logoutAttach,
  openPreview,
  planAttach,
  pullAccount,
  recordAttachConsent,
  type Run,
  runAttach,
} from "@/sync/attach";
import { type AccountDb, openAccountDb } from "@/sync/db";

type View =
  | { k: "reading" }
  | { k: "busyBefore" }
  | { k: "nothing" }
  | { k: "preview"; plan: AttachPlan }
  | { k: "sending" }
  | { k: "done" }
  | { k: "busy" }
  | { k: "resume"; offline: boolean }
  | { k: "refused"; refused: RefusedKey[]; labels: Label[]; asking?: boolean; kept?: boolean };

const KINDS: (keyof Counts)[] = [
  "sessions",
  "sets",
  "activities",
  "weighIns",
  "measures",
  "intake",
  "steps",
  "supplements",
  "programs",
];
// Each kind's icon on its domain's tint, as the rest of the app draws them.
const ICONS: Record<keyof Counts, [Domain, LucideIcon]> = {
  sessions: ["session", Dumbbell],
  sets: ["session", ListOrdered],
  activities: ["activity", Mountain],
  weighIns: ["body", Scale],
  measures: ["body", Ruler],
  intake: ["intake", Utensils],
  steps: ["activity", Footprints],
  supplements: ["intake", Pill],
  programs: ["session", CalendarDays],
};
// Counted in days: « Apports 12 jours ».
const IN_DAYS: readonly string[] = ["measures", "intake", "steps"];
// A value's unit, by the field that holds it.
const UNITS: Record<string, string> = {
  weightKg: "kg",
  waistCm: "cm",
  neckCm: "cm",
  hipCm: "cm",
  heightCm: "cm",
  kcal: "kcal",
  proteinG: "g",
};
const FOCUSABLE = "button:not([disabled]), [href], input, select, textarea, [tabindex='0']";
const root = () => document.getElementById("root");

// A label that does not fit wraps and the button grows: at the largest text it is never clipped.
const WRAPS = "h-auto min-h-11 w-full py-2 text-center whitespace-normal";

export function AttachFlow({ onClose }: { onClose: () => void }) {
  const { t, i18n } = useTranslation();
  const today = useToday();
  const account = useAccount();
  // The account opens after the sign-in comes back: the flow starts then, and reads the control
  // at every render, so a seal or a start refused while sending is never missed.
  const ready = account.kind === "open" && account.local;
  const control = useRef<{ begin: () => () => void; seal: () => Promise<() => void> }>(undefined);
  if (ready) control.current = account.attach;
  const origin = readInstance() ?? "";
  const instance = origin.replace(/^https?:\/\//, "");
  const [before] = useState(attachBefore);
  const [view, setView] = useState<View>({ k: "reading" });
  const [shown, setShown] = useState(false);
  const [progress, setProgress] = useState<[number, number] | null>(null);
  const run = useRef<(Run & { local: AccountDb; account: AccountDb }) | null>(null);
  const started = useRef(false);
  const ended = useRef(false);
  const viewNow = useRef(view.k);
  viewNow.current = view.k;
  const heading = useRef<HTMLHeadingElement>(null);
  const dialog = useRef<HTMLDivElement>(null);

  const what = (kind: string) =>
    i18n.exists(`native.attach.kinds.${kind}`)
      ? t(`native.attach.kinds.${kind}`)
      : t("native.attach.kinds.other");
  const day = (date: string) =>
    formatWeekday(date, i18n.language, today, { startOfLine: false, long: true });
  const name = (l: Label): string => {
    if (l.kind === "sets") {
      const exercise = l.exerciseId === undefined ? undefined : exerciseById(l.exerciseId)?.name;
      return t(exercise ? "native.attach.labelSetOf" : "native.attach.labelSet", {
        n: l.n ?? "",
        exercise,
        date: l.date ? day(l.date) : "",
      });
    }
    if (l.kind === "workouts" && l.code !== undefined)
      return t("native.attach.labelSession", {
        title: sessionTitle(l.code, t, l.name),
        date: l.date ? day(l.date) : "",
      });
    const key =
      l.name !== undefined && l.date !== undefined
        ? "labelNameDate"
        : l.name !== undefined
          ? "labelName"
          : l.date !== undefined
            ? "labelDate"
            : "labelKind";
    return t(`native.attach.${key}`, {
      what: what(l.kind),
      name: l.name,
      date: l.date ? day(l.date) : "",
    });
  };
  // « 19 novembre »: the day a value was entered.
  const entered = (at: string) =>
    new Intl.DateTimeFormat(i18n.language, { day: "numeric", month: "long" }).format(new Date(at));
  const value = (v: unknown, field: string) =>
    typeof v === "number"
      ? [new Intl.NumberFormat(i18n.language).format(v), UNITS[field]].filter(Boolean).join(" ")
      : typeof v === "string" && v.length <= 40 && !/^\d{4}-\d\d-\d\dT/.test(v)
        ? v
        : t("native.attach.version");

  // The session the sheet opened goes, once, and the phone gets its earlier address back. Nothing
  // waits on the network: the token is forgotten first (the logout still carries the one this
  // page read), the logout leaves while the address is still the instance's, and the window
  // closes whether it answers or not.
  function endSession() {
    if (ended.current) return;
    ended.current = true;
    const session = nativeSession();
    if (session !== null) void forgetMarked(() => session.forget()).catch(() => {});
    void logoutAttach().catch(() => {});
    if (before !== undefined) {
      if (before === null) forgetInstance();
      else writeInstance(before);
    }
  }

  useEffect(() => {
    heading.current?.focus();
  }, [view.k]);

  // Over the app: the page beneath takes no focus and no tap until the window ends.
  useEffect(() => {
    root()?.setAttribute("inert", "");
    return () => root()?.removeAttribute("inert");
  }, []);

  // Back, or the page left, before « Envoyer »: as « Pas maintenant ».
  useEffect(() => {
    const back = () => {
      if (viewNow.current === "preview" || viewNow.current === "reading") void notNow();
    };
    window.addEventListener("popstate", back);
    let mounted = true;
    return () => {
      window.removeEventListener("popstate", back);
      mounted = false;
      // A remount at once (a development double render) is no leaving.
      setTimeout(() => {
        if (mounted || ended.current) return;
        if (viewNow.current === "preview" || viewNow.current === "reading") void leave();
      });
    };
  }, []);

  useEffect(() => {
    if (!ready || started.current) return;
    started.current = true;
    clearAttachSignIn();
    void (async () => {
      const localId = readLocalId();
      const me = await attachIdentity();
      // Left meanwhile (Back, the page gone): nothing more is asked or written.
      if (ended.current) return;
      if (localId === null || typeof me === "string") {
        endSession();
        return setView({ k: "nothing" });
      }
      const local = await openAccountDb(localId, { local: true });
      const busy = (await local.get("activeSession", "current")) !== undefined;
      if (ended.current) return local.close();
      if (busy) {
        local.close();
        endSession();
        return setView({ k: "busyBefore" });
      }
      const consent = await recordAttachConsent(me.id);
      if (ended.current) return local.close();
      if (consent === null) {
        local.close();
        endSession();
        return setView({ k: "nothing" });
      }
      let pulled: AccountDb;
      try {
        pulled = await openPreview(me.id);
      } catch (error) {
        local.close();
        throw error;
      }
      if (ended.current) {
        local.close();
        return cancelAttach(pulled, me.id);
      }
      run.current = {
        local,
        account: pulled,
        localId,
        userId: me.id,
        displayName: me.displayName,
        consent,
        seal: () => control.current?.seal() ?? Promise.resolve(() => {}),
      };
      const refused = (await pullAccount(pulled, me.id)) !== null;
      if (ended.current || refused) {
        run.current = null;
        await cancelAttach(pulled, me.id);
        local.close();
        if (ended.current) return;
        endSession();
        return setView({ k: "nothing" });
      }
      const plan = await planAttach(local, pulled);
      // Nothing on this phone: nothing to show before sending.
      if (KINDS.every((k) => plan.counts[k] === 0)) return send(runAttach);
      setProgress([0, plan.changes]);
      setView({ k: "preview", plan });
    })().catch(() => {
      if (ended.current) return;
      endSession();
      setView({ k: "nothing" });
    });
    // Started once, as soon as the account the sign-in came back to is open.
  }, [ready]);

  async function send(how: (run: Run) => Promise<AttachResult>) {
    const r = run.current;
    if (!r) return;
    setView({ k: "sending" });
    const end = control.current?.begin();
    let result: AttachResult;
    try {
      result = await how({ ...r, progress: (n, total) => setProgress([n, total]) });
    } catch {
      result = { kind: "stopped", reason: "failed" };
    }
    if (result.kind !== "done") end?.();
    switch (result.kind) {
      case "done":
        return setView({ k: "done" });
      case "busy":
        return setView({ k: "busy" });
      case "refused": {
        const labels = await labelsOf(r.local, result.refused).catch(() =>
          result.refused.map(() => ({ kind: "other" })),
        );
        return setView({ k: "refused", refused: result.refused, labels });
      }
      case "stopped":
        if (result.reason === "offline" || result.reason === "failed")
          return setView({ k: "resume", offline: result.reason === "offline" });
        endSession();
        return setView({ k: "nothing" });
    }
  }

  // Nothing sent: the preview's store goes, the session ends, the phone is as before.
  async function leave() {
    const r = run.current;
    run.current = null;
    if (r) {
      await cancelAttach(r.account, r.userId);
      r.local.close();
    }
    endSession();
  }
  async function notNow() {
    await leave();
    onClose();
  }

  // `end`: no resume will need the session.
  const close = (end: boolean) => {
    run.current?.local.close();
    run.current?.account.close();
    if (end) endSession();
    onClose();
  };

  // The window keeps the focus: Tab and Shift+Tab go round inside it.
  const trap = (e: KeyboardEvent) => {
    if (e.key !== "Tab" || !dialog.current) return;
    const all = Array.from(dialog.current.querySelectorAll<HTMLElement>(FOCUSABLE));
    if (all.length === 0) return e.preventDefault();
    const [first, last] = [all[0]!, all[all.length - 1]!];
    const at = document.activeElement;
    if (e.shiftKey && (at === first || !dialog.current.contains(at) || at === heading.current)) {
      e.preventDefault();
      last.focus();
    } else if (!e.shiftKey && at === last) {
      e.preventDefault();
      first.focus();
    }
  };

  const title = (text: string) => (
    <h1
      ref={heading}
      id="attach-title"
      tabIndex={-1}
      className="display-title text-title-lg outline-none"
    >
      {text}
    </h1>
  );
  const count = (n: number, kind: string) =>
    IN_DAYS.includes(kind) ? t("native.attach.days", { count: n }) : String(n);
  const table = (label: string, counts: Counts, all: boolean) => (
    <>
      <h2
        id={`attach-${all ? "mine" : "theirs"}`}
        className="px-3 text-(length:--text-secondary) font-semibold text-muted-foreground"
      >
        {label}
      </h2>
      <ul
        aria-labelledby={`attach-${all ? "mine" : "theirs"}`}
        className="flex flex-col divide-y divide-border rounded-xl bg-card text-body"
      >
        {KINDS.filter((k) => all || counts[k] > 0).map((k) => (
          <li key={k} className="flex min-h-11 items-center gap-3 px-3 py-2">
            <DomainTile domain={ICONS[k][0]} icon={ICONS[k][1]} />
            <span className="flex-1 font-medium">{t(`native.attach.rows.${k}`)}</span>
            <span className="tabular-nums text-muted-foreground">{count(counts[k], k)}</span>
          </li>
        ))}
      </ul>
    </>
  );
  const sent =
    progress === null ? null : (
      <div className="rounded-xl bg-card p-4">
        <p className="display-title text-title-lg tabular-nums">
          {t("native.attach.progress", { sent: progress[0], total: progress[1] })}
        </p>
        <p className="text-(length:--text-secondary) text-muted-foreground">
          {t("native.attach.progressUnit")}
        </p>
      </div>
    );

  let body: ReactNode;
  switch (view.k) {
    case "reading":
      body = (
        <>
          {title(t("native.attach.title", { instance }))}
          <p role="status" className="text-body text-muted-foreground">
            {t("native.attach.reading")}
          </p>
        </>
      );
      break;
    case "sending":
      body = (
        <>
          {title(t("native.attach.sendingTitle", { instance }))}
          <div role="status">
            {sent ?? <p className="text-body">{t("native.attach.sending", { instance })}</p>}
          </div>
          <p className="text-body text-muted-foreground">{t("native.attach.sendingNote")}</p>
        </>
      );
      break;
    case "preview": {
      const { counts, accountCounts, overlaps } = view.plan;
      const theirs = KINDS.some((k) => accountCounts[k] > 0);
      body = (
        <>
          {title(t("native.attach.title", { instance }))}
          <p className="text-body text-muted-foreground">{t("native.attach.intro")}</p>
          {table(t("native.attach.mine"), counts, true)}
          {theirs && table(t("native.attach.theirs"), accountCounts, false)}
          {theirs && (
            <p className="px-3 text-(length:--text-secondary) text-muted-foreground">
              {t("native.attach.noDuplicates")}
            </p>
          )}
          {overlaps.length > 0 && (
            <div className="flex flex-col gap-2">
              <button
                type="button"
                aria-expanded={shown}
                aria-controls="attach-overlaps"
                className="flex min-h-11 items-center gap-3 rounded-xl bg-card px-3 py-2 text-left"
                onClick={() => setShown((s) => !s)}
              >
                <ArrowRightLeft aria-hidden className="size-5 shrink-0" />
                <span className="flex flex-1 flex-col">
                  <span className="text-body font-semibold">
                    {t("native.attach.overlaps", { count: overlaps.length })}
                  </span>
                  <span className="text-(length:--text-secondary) text-muted-foreground">
                    {t("native.attach.overlapsKept")}
                  </span>
                </span>
                <ChevronRight
                  aria-hidden
                  className={`size-5 shrink-0 text-muted-foreground transition-transform duration-(--tint-duration) ease-out ${shown ? "rotate-90" : ""}`}
                />
              </button>
              {shown && (
                <ul
                  id="attach-overlaps"
                  aria-label={t("native.attach.bothSides")}
                  className="flex flex-col divide-y divide-border rounded-xl bg-card text-(length:--text-secondary)"
                >
                  {overlaps.map((o) => {
                    const mine = [o.local, "fromLocal", o.localAt] as const;
                    const theirs = [o.account, "fromAccount", o.accountAt] as const;
                    const [kept, replaced] = o.kept === "local" ? [mine, theirs] : [theirs, mine];
                    const line = (side: typeof mine | typeof theirs, key: string) => {
                      const words = t(`native.attach.${key}`, {
                        value: value(side[0], o.field),
                        side: t(`native.attach.${side[1]}`),
                      });
                      return side[2]
                        ? t("native.attach.enteredOn", { words, date: entered(side[2]) })
                        : words;
                    };
                    return (
                      <li key={`${o.kind}|${o.key}|${o.field}`} className="break-words px-3 py-2">
                        <p className="font-semibold">{name(o.label)}</p>
                        <p className="flex items-start gap-2">
                          <Check aria-hidden className="mt-0.5 size-4 shrink-0" />
                          <span>{line(kept, "keptValue")}</span>
                        </p>
                        <p className="flex items-start gap-2 text-muted-foreground">
                          <Undo2 aria-hidden className="mt-0.5 size-4 shrink-0" />
                          <span>{line(replaced, "replacedValue")}</span>
                        </p>
                      </li>
                    );
                  })}
                </ul>
              )}
              {shown && (
                <p className="px-3 text-(length:--text-secondary) text-muted-foreground">
                  {t("native.attach.latestWins")}
                </p>
              )}
            </div>
          )}
          <Button type="button" className="mt-2" onClick={() => void send(runAttach)}>
            {t("native.attach.send")}
          </Button>
          <Button
            type="button"
            variant="text"
            className="self-center"
            onClick={() => void notNow()}
          >
            {t("native.attach.notNow")}
          </Button>
        </>
      );
      break;
    }
    case "done":
      body = (
        <>
          {title(t("native.attach.done", { instance }))}
          <p className="text-body">{t("native.attach.doneBody")}</p>
          <Button type="button" className="mt-2" onClick={() => location.replace("/")}>
            {t("native.attach.continue")}
          </Button>
        </>
      );
      break;
    case "resume":
      body = (
        <>
          <WifiOff aria-hidden className="size-7" />
          {title(t("native.attach.resumeTitle"))}
          {sent}
          <p className="text-body">
            {t(view.offline ? "native.attach.resumeOffline" : "native.attach.resumeFailed")}
          </p>
          <Button type="button" className="mt-2" onClick={() => void send(runAttach)}>
            {t("native.attach.retry")}
          </Button>
          <Button type="button" variant="text" className="self-center" onClick={() => close(false)}>
            {t("native.attach.later")}
          </Button>
        </>
      );
      break;
    case "refused":
      body = (
        <>
          {title(t("native.attach.refusedTitle"))}
          <p className="text-body">{t("native.attach.refusedBody")}</p>
          <ul aria-labelledby="attach-title" className="flex flex-col gap-1 text-body">
            {view.refused.map((r, i) => (
              <li key={`${r.kind}|${r.key}|${r.field ?? ""}|${r.at}`} className="break-words">
                {name(view.labels[i] ?? { kind: "other" })}
              </li>
            ))}
          </ul>
          {view.kept ? (
            <>
              <p role="status" className="text-body">
                {t("native.attach.keepNote")}
              </p>
              <Button type="button" onClick={() => close(true)}>
                {t("native.attach.ok")}
              </Button>
            </>
          ) : (
            <>
              <Button
                type="button"
                className={`mt-2 ${WRAPS}`}
                onClick={() => setView({ ...view, kept: true })}
              >
                {t("native.attach.keep")}
              </Button>
              <Button
                type="button"
                variant="destructive"
                className={WRAPS}
                onClick={() => setView({ ...view, asking: true })}
              >
                {t("native.attach.abandon")}
              </Button>
            </>
          )}
          {view.asking && (
            <ActionSheet
              title={t("native.attach.abandonTitle")}
              body={t("native.attach.abandonBody")}
              confirm={t("native.attach.abandonConfirm")}
              onConfirm={() => void send(abandonRefused)}
              onClose={() => setView({ ...view, asking: false })}
            />
          )}
        </>
      );
      break;
    default: {
      const [head, line] =
        view.k === "busyBefore"
          ? [t("native.attach.busyBefore"), t("native.attach.nothingSent")]
          : view.k === "busy"
            ? [t("native.attach.busy"), t("native.attach.busyBody")]
            : [t("native.attach.nothingTitle", { instance }), t("native.attach.nothingSent")];
      body = (
        <>
          {title(head)}
          <p className="text-body">{line}</p>
          {/* An open séance after the tap resumes at the next launch: its session stays. */}
          <Button type="button" className="mt-2" onClick={() => close(view.k !== "busy")}>
            {t("native.attach.ok")}
          </Button>
        </>
      );
    }
  }
  return createPortal(
    <div
      ref={dialog}
      role="dialog"
      aria-modal="true"
      aria-labelledby="attach-title"
      onKeyDown={trap}
      className="fixed inset-0 z-40 overflow-y-auto bg-background px-4 pt-[max(1rem,env(safe-area-inset-top))] pb-8"
    >
      <section className="mx-auto flex max-w-xl flex-col gap-4">{body}</section>
    </div>,
    document.body,
  );
}

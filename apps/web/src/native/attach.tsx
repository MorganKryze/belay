// « Envoyer tes données vers <instance> ? »: after the address, the notice and the sign-in from
// local Réglages, this phone's records are counted against the account's and sent only on
// « Envoyer ». « Pas maintenant » ends the session just opened and the phone stays local.
// Loaded on demand, only once such a sign-in has come back.
import "@/i18n/lazy";
import type { Counts } from "@belay/shared/sync/export/changes";
import { type ReactNode, useEffect, useRef, useState } from "react";
import { useTranslation } from "react-i18next";
import { ActionSheet } from "@/components/action-sheet";
import { Button } from "@/components/ui/button";
import { clearAttachSignIn, readLocalId, type RefusedKey } from "@/lib/local-mode";
import { nativeSession, readInstance } from "@/lib/platform";
import { useAccount } from "@/sync/account";
import {
  abandonRefused,
  type AttachPlan,
  type AttachResult,
  attachIdentity,
  cancelAttach,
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
  | { k: "resume" }
  | { k: "refused"; refused: RefusedKey[]; asking?: boolean; kept?: boolean };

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

// A refused change's kind, as the overlaps name the rows.
const ROW_OF: Record<string, string> = {
  weight: "weights",
  measure: "measures",
  intake: "intake",
  steps: "steps",
  profile: "profile",
  supplement: "supplements",
  supplementLog: "supplementLogs",
  annotation: "annotations",
  program: "programs",
  programSlot: "programs",
  activity: "activities",
  workout: "workouts",
  set: "sets",
};

// The session the sheet just opened goes: the phone stays as it was before the sign-in.
const endSession = () =>
  nativeSession()
    ?.forget()
    .catch(() => {});

export function AttachFlow({ onClose }: { onClose: () => void }) {
  const { t, i18n } = useTranslation();
  const account = useAccount();
  const control = useRef(account.kind === "open" && account.local ? account.attach : undefined);
  const origin = readInstance() ?? "";
  const instance = origin.replace(/^https?:\/\//, "");
  const [view, setView] = useState<View>({ k: "reading" });
  const [shown, setShown] = useState(false);
  const run = useRef<(Run & { local: AccountDb; account: AccountDb }) | null>(null);
  const started = useRef(false);
  const heading = useRef<HTMLHeadingElement>(null);
  const what = (kind: string) =>
    i18n.exists(`native.attach.kinds.${kind}`)
      ? t(`native.attach.kinds.${kind}`)
      : t("native.attach.kinds.other");

  useEffect(() => {
    heading.current?.focus();
  }, [view.k]);

  useEffect(() => {
    if (started.current) return;
    started.current = true;
    clearAttachSignIn();
    void (async () => {
      const localId = readLocalId();
      const me = await attachIdentity();
      if (localId === null || typeof me === "string") {
        await endSession();
        return setView({ k: "nothing" });
      }
      const local = await openAccountDb(localId, { local: true });
      if ((await local.get("activeSession", "current")) !== undefined) {
        local.close();
        await endSession();
        return setView({ k: "busyBefore" });
      }
      const consent = await recordAttachConsent(me.id);
      if (consent === null) {
        local.close();
        await endSession();
        return setView({ k: "nothing" });
      }
      const pulled = await openPreview(me.id);
      run.current = {
        local,
        account: pulled,
        localId,
        userId: me.id,
        displayName: me.displayName,
        consent,
        ...(control.current && { seal: control.current.seal }),
      };
      if ((await pullAccount(pulled, me.id)) !== null) {
        await cancelAttach(pulled, me.id);
        local.close();
        await endSession();
        return setView({ k: "nothing" });
      }
      const plan = await planAttach(local, pulled);
      // Nothing on this phone: nothing to show before sending.
      if (KINDS.every((k) => plan.counts[k] === 0)) return send(runAttach);
      setView({ k: "preview", plan });
    })().catch(() => setView({ k: "nothing" }));
    // Started once, with the account the sign-in came back to.
  }, []);

  async function send(how: (run: Run) => Promise<AttachResult>) {
    const r = run.current;
    if (!r) return;
    setView({ k: "sending" });
    const end = control.current?.begin();
    let result: AttachResult;
    try {
      result = await how(r);
    } catch {
      result = { kind: "stopped", reason: "failed" };
    }
    if (result.kind !== "done") end?.();
    switch (result.kind) {
      case "done":
        return setView({ k: "done" });
      case "busy":
        return setView({ k: "busy" });
      case "refused":
        return setView({ k: "refused", refused: result.refused });
      case "stopped":
        if (result.reason === "offline" || result.reason === "failed")
          return setView({ k: "resume" });
        await endSession();
        return setView({ k: "nothing" });
    }
  }

  async function notNow() {
    const r = run.current;
    if (r) {
      await cancelAttach(r.account, r.userId);
      r.local.close();
    }
    await endSession();
    onClose();
  }

  const close = () => {
    run.current?.local.close();
    run.current?.account.close();
    onClose();
  };

  const title = (text: string) => (
    <h1 ref={heading} tabIndex={-1} className="display-title text-title-lg outline-none">
      {text}
    </h1>
  );
  let body: ReactNode;
  switch (view.k) {
    case "reading":
    case "sending":
      body = (
        <>
          {title(t("native.attach.title", { instance }))}
          <p role="status" className="text-body text-muted-foreground">
            {view.k === "reading"
              ? t("native.attach.reading")
              : t("native.attach.sending", { instance })}
          </p>
        </>
      );
      break;
    case "preview": {
      const { counts, overlaps } = view.plan;
      body = (
        <>
          {title(t("native.attach.title", { instance }))}
          <p className="text-body text-muted-foreground">{t("native.attach.intro")}</p>
          <ul className="flex flex-col gap-1 text-body">
            {KINDS.map((k) => (
              <li key={k}>{t(`native.attach.${k}`, { count: counts[k] })}</li>
            ))}
          </ul>
          {overlaps.length > 0 && (
            <div className="flex flex-col gap-2">
              <p className="text-body">{t("native.attach.overlaps", { count: overlaps.length })}</p>
              <Button
                type="button"
                variant="text"
                aria-expanded={shown}
                aria-controls="attach-overlaps"
                className="-ml-3 self-start"
                onClick={() => setShown((s) => !s)}
              >
                {t(shown ? "native.attach.hideOverlaps" : "native.attach.showOverlaps")}
              </Button>
              {shown && (
                <ul
                  id="attach-overlaps"
                  className="flex flex-col gap-1 text-(length:--text-secondary)"
                >
                  {overlaps.map((o) => (
                    <li key={`${o.kind}|${o.key}|${o.field}`} className="break-words">
                      {t("native.attach.overlap", {
                        what: what(o.kind),
                        key: o.key,
                        kept: t(
                          o.kept === "local"
                            ? "native.attach.keptLocal"
                            : "native.attach.keptAccount",
                        ),
                      })}
                    </li>
                  ))}
                </ul>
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
    case "refused":
      body = (
        <>
          {title(t("native.attach.refusedTitle"))}
          <p className="text-body">{t("native.attach.refusedBody")}</p>
          <ul className="flex flex-col gap-1 text-body">
            {view.refused.map((r) => (
              <li key={`${r.kind}|${r.key}|${r.field ?? ""}|${r.at}`} className="break-words">
                {t("native.attach.refusedItem", { what: what(ROW_OF[r.kind] ?? ""), key: r.key })}
              </li>
            ))}
          </ul>
          {view.kept ? (
            <>
              <p role="status" className="text-body">
                {t("native.attach.keepNote")}
              </p>
              <Button type="button" onClick={close}>
                {t("native.attach.ok")}
              </Button>
            </>
          ) : (
            <>
              <Button
                type="button"
                className="mt-2"
                onClick={() => setView({ ...view, kept: true })}
              >
                {t("native.attach.keep")}
              </Button>
              <Button
                type="button"
                variant="destructive"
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
            : view.k === "resume"
              ? [t("native.attach.resumeTitle"), t("native.attach.resume")]
              : [t("native.attach.nothingTitle", { instance }), t("native.attach.nothingSent")];
      body = (
        <>
          {title(head)}
          <p className="text-body">{line}</p>
          <Button type="button" className="mt-2" onClick={close}>
            {t("native.attach.ok")}
          </Button>
        </>
      );
    }
  }
  return (
    <div className="fixed inset-0 z-40 overflow-y-auto bg-background px-4 pt-[max(1rem,env(safe-area-inset-top))] pb-8">
      <section className="mx-auto flex max-w-xl flex-col gap-4">{body}</section>
    </div>
  );
}

// Réglages' Compte in local mode, on the Android app: « Utilisation locale », « Connecter à un
// serveur », the project's privacy text, the notice, and « Effacer les données de cet appareil ».
// Loaded only while local: it reads nothing from an instance.
import "@/i18n/lazy";
import { openWorkout } from "@belay/shared/training/rules";
import { Hand, Server, Smartphone } from "lucide-react";
import { useEffect, useRef, useState } from "react";
import { useTranslation } from "react-i18next";
import { ActionSheet } from "@/components/action-sheet";
import { GroupedList, RowAnchor, RowButton, RowText } from "@/components/grouped-list";
import { takeAttachFailed } from "@/lib/attach-marks";
import { readAttach } from "@/lib/local-mode";
import { InstanceSetup } from "@/native/instance-setup";
import { type OpenAccount, useHistory } from "@/sync/account";
import { exportAccount, SaveFailed } from "./data-group";

// The project's own text, the one local mode answers to: no instance is involved.
const PRIVACY_TEXT = "https://github.com/MorganKryze/belay/blob/main/PRIVACY.md";

const onServerStep = () => (history.state as { server?: unknown } | null)?.server === true;

// `account` is null when this device's store never opened: there is no séance it could lose, and
// erasing is the way out.
export function LocalAccountGroup({
  account,
  erase: eraseStore,
}: {
  account: OpenAccount | null;
  erase: () => Promise<void>;
}) {
  const { t, i18n } = useTranslation();
  const [exported, setExported] = useState<
    { name: string } | "cancelled" | "failed" | "saveFailed" | null
  >(null);
  const [server, setServer] = useState(onServerStep);
  const [asking, setAsking] = useState(false);
  const [busy, setBusy] = useState(false);
  const [failed, setFailed] = useState(false);
  // An open séance holds the attach as it holds the erase: said before the address.
  const [held, setHeld] = useState(false);
  const [signInFailed] = useState(takeAttachFailed);
  const connectRow = useRef<HTMLButtonElement>(null);
  const eraseRow = useRef<HTMLButtonElement>(null);
  const past = useHistory(account);
  // Unknown until the history is read: the sheet waits rather than guess. A read that fails
  // refuses the erase: a séance it could not see might be open.
  const open: boolean | "unread" | undefined =
    account === null
      ? false
      : past.failureCount > 0
        ? "unread"
        : past.data &&
          openWorkout(past.data.workouts, { sets: past.data.sets, now: new Date() }) !== null;

  useEffect(() => {
    // The system's Back from the address returns to Réglages, on the row that opened it.
    const follow = () => setServer(onServerStep());
    window.addEventListener("popstate", follow);
    return () => window.removeEventListener("popstate", follow);
  }, []);
  const wasServer = useRef(server);
  useEffect(() => {
    if (wasServer.current && !server) connectRow.current?.focus();
    wasServer.current = server;
  }, [server]);
  const unfinished = useRef<HTMLHeadingElement>(null);
  useEffect(() => {
    if (failed) unfinished.current?.focus();
  }, [failed]);

  async function erase() {
    setBusy(true);
    try {
      await eraseStore();
    } catch (error) {
      console.error("local: erase failed:", error instanceof Error ? error.name : "unknown");
      // The mark stays: the store never reopens, and the next launch finishes the erase.
      setBusy(false);
      setFailed(true);
      return;
    }
    // Erased: the app starts again, with no account, on its first screen.
    location.replace("/");
  }
  // The mark is set: the store never reopens and the next launch finishes the erase, so this
  // launch ends here, over the whole app, with no retry that could only mislead.
  if (failed)
    return (
      <section
        role="alert"
        aria-labelledby="erase-unfinished"
        className="fixed inset-0 z-50 flex flex-col justify-center gap-4 bg-background px-6"
      >
        <h1
          ref={unfinished}
          id="erase-unfinished"
          tabIndex={-1}
          className="display-title text-title-lg"
        >
          {t("settings.local.eraseFailed")}
        </h1>
      </section>
    );

  // The instance's address, as the first screen leads to it; once signed in, Réglages shows
  // what would be sent, and nothing leaves before « Envoyer ».
  if (server)
    return (
      <div className="fixed inset-0 z-40 overflow-y-auto bg-background px-4 pt-[max(1rem,env(safe-area-inset-top))] pb-8">
        <div className="mx-auto max-w-xl">
          <InstanceSetup attach onCancel={() => history.back()} />
        </div>
      </div>
    );

  return (
    <div className="flex flex-col gap-2">
      {signInFailed && (
        <p role="alert" className="px-4 text-body">
          {t(`signin.${signInFailed}`)}
        </p>
      )}
      <GroupedList
        label={t("settings.accountGroup")}
        footer={<span className="block w-fit bg-background">{t("settings.local.notice")}</span>}
      >
        <RowText
          icon={Smartphone}
          label={t("settings.local.title")}
          detail={t("settings.local.line")}
        />
        {/* A resume the instance's version held at launch: said while its mark waits, gone once
            « Pas maintenant » or an abandon drops it. */}
        {account?.attachHeld && readAttach() !== null && (
          <p role="status" className="px-4 py-2 text-body text-muted-foreground">
            {t(
              account.attachHeld === "instance-ahead"
                ? "sync.instanceAhead"
                : "sync.instanceBehind",
            )}
          </p>
        )}
        <RowButton
          ref={connectRow}
          icon={Server}
          label={t("settings.local.connect")}
          trailing="push"
          onClick={() => {
            if (open === true) return setHeld(true);
            history.pushState({ ...(history.state as object | null), server: true }, "");
            setServer(true);
          }}
        />
        <RowAnchor
          // No new tab: the app hands a page off its own origin to the system's browser.
          href={PRIVACY_TEXT}
          rel="noopener noreferrer"
          icon={Hand}
          label={t("settings.privacy")}
          trailing="external"
          aria-label={`${t("settings.privacy")} ${t("settings.opensBrowser")}`}
        />
      </GroupedList>
      <div className="mt-6">
        <GroupedList>
          <RowButton
            ref={eraseRow}
            destructive
            label={t("settings.local.erase")}
            disabled={busy}
            onClick={() => {
              setFailed(false);
              setExported(null);
              setAsking(true);
            }}
          />
        </GroupedList>
      </div>
      {busy && (
        <p role="status" className="px-4 text-body">
          {t("settings.local.erasing")}
        </p>
      )}
      {held && (
        <ActionSheet
          title={t("settings.deleteOpenTitle")}
          body={t("settings.local.connectOpenBody")}
          cancel={t("settings.deleteOpenOk")}
          onClose={() => setHeld(false)}
        />
      )}
      {asking && open === "unread" && (
        <ActionSheet
          title={t("settings.local.unreadTitle")}
          body={t("settings.local.unreadBody")}
          cancel={t("settings.deleteOpenOk")}
          onClose={() => setAsking(false)}
        />
      )}
      {asking && open === true && (
        <ActionSheet
          title={t("settings.deleteOpenTitle")}
          body={t("settings.local.openBody")}
          cancel={t("settings.deleteOpenOk")}
          onClose={() => setAsking(false)}
        />
      )}
      {asking && open === false && (
        <ActionSheet
          title={t("settings.local.eraseTitle")}
          body={
            <>
              {t("settings.local.eraseBody")}
              {exported !== null && (
                <span
                  role={
                    typeof exported === "object" || exported === "cancelled" ? "status" : "alert"
                  }
                  className="mt-2 block font-semibold text-foreground"
                >
                  {typeof exported === "object"
                    ? t("settings.data.saved", { name: exported.name })
                    : t(
                        exported === "cancelled"
                          ? "settings.data.notSaved"
                          : exported === "failed"
                            ? "settings.data.exportFailed"
                            : "settings.data.saveFailed",
                      )}
                </span>
              )}
            </>
          }
          primary={
            account
              ? {
                  label: t("settings.deleteExportFirst"),
                  keepOpen: true,
                  onSelect: () => {
                    setExported(null);
                    void exportAccount(account, i18n.language === "en" ? "en" : "fr").then(
                      ({ name, saved }) =>
                        setExported(saved === "cancelled" ? "cancelled" : { name }),
                      (error: unknown) =>
                        setExported(error instanceof SaveFailed ? "saveFailed" : "failed"),
                    );
                  },
                }
              : undefined
          }
          confirm={t("settings.local.eraseConfirm")}
          busy={busy}
          onConfirm={() => void erase()}
          onClose={() => setAsking(false)}
        />
      )}
    </div>
  );
}

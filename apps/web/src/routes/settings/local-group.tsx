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
import { InstanceSetup } from "@/native/instance-setup";
import { type OpenAccount, useHistory } from "@/sync/account";

// The project's own text, the one local mode answers to: no instance is involved.
const PRIVACY_TEXT = "https://github.com/MorganKryze/belay/blob/main/PRIVACY.md";
// Set when an erase failed, read after the restart that reopens the store.
const ERASE_FAILED = "belay.localEraseFailed";

const onServerStep = () => (history.state as { server?: unknown } | null)?.server === true;

export function LocalAccountGroup({ account }: { account: OpenAccount }) {
  const { t } = useTranslation();
  const [server, setServer] = useState(onServerStep);
  const [asking, setAsking] = useState(false);
  const [busy, setBusy] = useState(false);
  // Kept until the person tries again: Réglages can mount twice as the store opens.
  const [failed, setFailed] = useState(() => sessionStorage.getItem(ERASE_FAILED) !== null);
  const connectRow = useRef<HTMLButtonElement>(null);
  const eraseRow = useRef<HTMLButtonElement>(null);
  const past = useHistory(account);
  // Unknown until the history is read: the sheet waits rather than guess.
  const open =
    past.failureCount > 0
      ? false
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
  useEffect(() => {
    if (failed) eraseRow.current?.focus();
  }, [failed]);

  async function erase() {
    setBusy(true);
    try {
      await account.erase();
    } catch (error) {
      console.error("local: erase failed:", error instanceof Error ? error.name : "unknown");
      // The store is whole and its id kept: the app starts again on it and says so.
      sessionStorage.setItem(ERASE_FAILED, "1");
      location.replace("/settings");
      return;
    }
    // Erased: the app starts again, with no account, on its first screen.
    location.replace("/");
  }

  // The instance's address, as the first screen leads to it. What follows, sending this
  // phone's data, is not offered yet: nothing local leaves from here.
  if (server)
    return (
      <div className="fixed inset-0 z-40 overflow-y-auto bg-background px-4 pt-[max(1rem,env(safe-area-inset-top))] pb-8">
        <div className="mx-auto max-w-xl">
          <InstanceSetup onCancel={() => history.back()} />
        </div>
      </div>
    );

  return (
    <div className="flex flex-col gap-2">
      <GroupedList
        label={t("settings.accountGroup")}
        footer={<span className="block w-fit bg-background">{t("settings.local.notice")}</span>}
      >
        <RowText
          icon={Smartphone}
          label={t("settings.local.title")}
          detail={t("settings.local.line")}
        />
        <RowButton
          ref={connectRow}
          icon={Server}
          label={t("settings.local.connect")}
          trailing="push"
          onClick={() => {
            history.pushState({ ...(history.state as object | null), server: true }, "");
            setServer(true);
          }}
        />
        <RowAnchor
          href={PRIVACY_TEXT}
          target="_blank"
          rel="noopener noreferrer"
          icon={Hand}
          label={t("settings.privacy")}
          aria-label={`${t("settings.privacy")} ${t("settings.newTab")}`}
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
              sessionStorage.removeItem(ERASE_FAILED);
              setFailed(false);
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
      {failed && (
        <p role="alert" className="px-4 text-body">
          {t("settings.local.eraseFailed")}
        </p>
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
          body={t("settings.local.eraseBody")}
          confirm={t("settings.local.eraseConfirm")}
          busy={busy}
          onConfirm={() => void erase()}
          onClose={() => setAsking(false)}
        />
      )}
    </div>
  );
}

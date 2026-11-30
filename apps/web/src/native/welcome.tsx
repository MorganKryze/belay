// The Android app's first screen, on a phone that keeps no account, no instance and no local store:
// « Utilisation locale », recommended because it never blocks a later sync, or « Connecter à un
// serveur », which leads to the instance's address. Loaded on the phone only.
import "@/i18n/lazy";
import { ChevronRight, Server, Smartphone } from "lucide-react";
import { type ReactNode, type Ref, useEffect, useRef, useState } from "react";
import { useTranslation } from "react-i18next";
import { FieldError } from "@/components/field-error";
import { cardSurface } from "@/components/surfaces";
import { offersLocalMode } from "@/lib/platform";
import { erasePending, startLocal } from "@/sync/local-account";
import { InstanceSetup } from "./instance-setup";

const onServerStep = () => (history.state as { server?: unknown } | null)?.server === true;

// The first launch: on Android local mode or a server, elsewhere the instance's address.
// `deleted`: an account was just deleted, and this device's copy erased.
export const FirstScreen = ({ deleted = false }: { deleted?: boolean }) =>
  offersLocalMode() ? <Welcome deleted={deleted} /> : <InstanceSetup />;

export function Welcome({ deleted = false }: { deleted?: boolean }) {
  const { t } = useTranslation();
  const [server, setServer] = useState(onServerStep);
  const [busy, setBusy] = useState(false);
  const [failed, setFailed] = useState(false);
  const serverCard = useRef<HTMLButtonElement>(null);
  const back = useRef(false);
  useEffect(() => {
    // Back from the address returns here; back from its notice stays on the address.
    const follow = () => {
      const on = onServerStep();
      back.current = !on;
      setServer(on);
    };
    window.addEventListener("popstate", follow);
    return () => window.removeEventListener("popstate", follow);
  }, []);
  useEffect(() => {
    // Back from the address, on the card that opened it.
    if (!server && back.current) {
      back.current = false;
      serverCard.current?.focus();
    }
  }, [server]);

  // An earlier erase the launch's sweep could not finish: no local start until it has.
  const [finishing] = useState(erasePending);
  async function chooseLocal() {
    if (busy || finishing) return;
    setBusy(true);
    setFailed(false);
    try {
      await startLocal();
    } catch (error) {
      console.error("welcome: local not started:", error instanceof Error ? error.name : "unknown");
      setBusy(false);
      setFailed(true);
      return;
    }
    // The account is read once per launch: the app starts again on the local store, from the
    // bundle, with nothing sent.
    location.replace("/");
  }

  if (server)
    return (
      <InstanceSetup
        onCancel={() => {
          back.current = true;
          history.back();
        }}
      />
    );
  return (
    <section className="flex flex-col gap-4 pt-6">
      {deleted && (
        // The same tinted card as on the web's home, above what the screen offers.
        <p role="status" className="rounded-field bg-track p-3 text-(length:--text-secondary)">
          {t("account.deleted")}
        </p>
      )}
      <span
        aria-hidden
        className="size-16 bg-foreground"
        style={{ mask: "url(/logo.svg) center / contain no-repeat" }}
      />
      <div>
        <h1 className="display-title text-title-lg">{t("native.welcome.title")}</h1>
        <p className="mt-1.5 text-body text-muted-foreground">{t("native.welcome.question")}</p>
      </div>
      {finishing && (
        <p role="status" className="text-body">
          {t("native.welcome.erasing")}
        </p>
      )}
      <Choice
        icon={<Smartphone aria-hidden className="size-6" />}
        disabled={finishing}
        blue
        title={t("native.welcome.local")}
        tag={t("native.welcome.recommended")}
        lines={[t("native.welcome.localStays"), t("native.welcome.localLater")]}
        busy={busy}
        onClick={() => void chooseLocal()}
      />
      {failed && <FieldError id="welcome-failed">{t("native.welcome.failed")}</FieldError>}
      <Choice
        icon={<Server aria-hidden className="size-6" />}
        title={t("native.welcome.server")}
        lines={[t("native.welcome.serverLine")]}
        disabled={finishing}
        buttonRef={serverCard}
        onClick={() => {
          // A step of its own in the history: the system's Back returns to the cards.
          history.pushState({ server: true }, "");
          setServer(true);
        }}
      />
    </section>
  );
}

// A whole card as one button; the recommended one holds the screen's blue in its tile.
function Choice({
  icon,
  title,
  tag,
  lines,
  blue = false,
  busy = false,
  disabled = false,
  buttonRef,
  onClick,
}: {
  icon: ReactNode;
  title: string;
  tag?: string;
  lines: string[];
  blue?: boolean;
  busy?: boolean;
  disabled?: boolean;
  buttonRef?: Ref<HTMLButtonElement>;
  onClick: () => void;
}) {
  return (
    <button
      ref={buttonRef}
      type="button"
      aria-busy={busy || undefined}
      disabled={disabled}
      onClick={onClick}
      className={`${cardSurface} flex w-full flex-col gap-3 p-[18px] text-left active:opacity-75 disabled:opacity-50`}
    >
      <span className="flex w-full items-center justify-between">
        <span
          className={`flex size-11 items-center justify-center rounded-field ${blue ? "bg-mark text-on-mark" : "bg-track text-foreground"}`}
        >
          {icon}
        </span>
        <ChevronRight aria-hidden className="size-5 text-muted-foreground" />
      </span>
      <span className="flex flex-wrap items-center gap-x-2 gap-y-1.5">
        <span className="text-title-card">{title}</span>
        {tag && (
          <span className="rounded-full bg-track px-2.5 py-1 text-(length:--text-secondary) font-semibold">
            {tag}
          </span>
        )}
      </span>
      {lines.map((line) => (
        <span key={line} className="text-(length:--text-secondary) text-muted-foreground">
          {line}
        </span>
      ))}
    </button>
  );
}

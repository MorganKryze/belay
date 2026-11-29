// The Android app's first screen, on a phone that keeps no account, no instance and no local store:
// « Utilisation locale », recommended because it never blocks a later sync, or « Connecter à un
// serveur », which leads to the instance's address. Loaded on the phone only.
import "@/i18n/lazy";
import { ChevronRight, Server, Smartphone } from "lucide-react";
import { type ReactNode, useEffect, useState } from "react";
import { useTranslation } from "react-i18next";
import { cardSurface } from "@/components/surfaces";
import { startLocal } from "@/sync/local-account";
import { InstanceSetup } from "./instance-setup";

const onServerStep = () => (history.state as { server?: unknown } | null)?.server === true;

export function Welcome() {
  const { t } = useTranslation();
  const [server, setServer] = useState(onServerStep);
  useEffect(() => {
    // Back from the address returns here; back from its notice stays on the address.
    const follow = () => setServer(onServerStep());
    window.addEventListener("popstate", follow);
    return () => window.removeEventListener("popstate", follow);
  }, []);

  async function chooseLocal() {
    await startLocal();
    // The account is read once per launch: the app starts again on the local store, from the
    // bundle, with nothing sent.
    location.replace("/");
  }

  if (server) return <InstanceSetup onCancel={() => history.back()} />;
  return (
    <section className="flex flex-col gap-4 pt-6">
      <span
        aria-hidden
        className="size-16 bg-foreground"
        style={{ mask: "url(/logo.svg) center / contain no-repeat" }}
      />
      <div>
        <h1 className="display-title text-title-lg">{t("native.welcome.title")}</h1>
        <p className="mt-1.5 text-body text-muted-foreground">{t("native.welcome.question")}</p>
      </div>
      <Choice
        icon={<Smartphone aria-hidden className="size-6" />}
        blue
        title={t("native.welcome.local")}
        tag={t("native.welcome.recommended")}
        lines={[t("native.welcome.localStays"), t("native.welcome.localLater")]}
        onClick={() => void chooseLocal()}
      />
      <Choice
        icon={<Server aria-hidden className="size-6" />}
        title={t("native.welcome.server")}
        lines={[t("native.welcome.serverLine")]}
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
  onClick,
}: {
  icon: ReactNode;
  title: string;
  tag?: string;
  lines: string[];
  blue?: boolean;
  onClick: () => void;
}) {
  return (
    <button
      type="button"
      onClick={onClick}
      className={`${cardSurface} flex w-full flex-col gap-3 p-[18px] text-left active:opacity-75`}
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

import "@/i18n/lazy";
import {
  ArrowUpRight,
  Clock,
  Eye,
  Hand,
  Heart,
  MapPin,
  Server,
  ShieldCheck,
  type LucideIcon,
} from "lucide-react";
import { type ReactNode, useEffect, useRef, useState } from "react";
import { useTranslation } from "react-i18next";
import { PageHeader } from "@/components/page-header";
import { groupCard, groupSurface } from "@/components/surfaces";
import { Button } from "@/components/ui/button";
import { keepConsent } from "@/lib/consent";
import { isNative } from "@/lib/platform";

// What an instance tells about itself before anyone signs in (`/api/instance`).
type Notice = {
  version: number;
  operator: string | null;
  contact: string | null;
  location: string | null;
  backupDays: number | null;
};

const text = (v: unknown): string | null => (typeof v === "string" && v.trim() !== "" ? v : null);

// Asked of the instance named, never of the stored one: in the app, the address is not kept until
// the person has agreed.
async function readNotice(origin: string): Promise<Notice> {
  const res = await fetch(isNative() ? `${origin}/api/instance` : "/api/instance", {
    credentials: isNative() ? "omit" : "same-origin",
  });
  if (!res.ok) throw new Error(`GET /api/instance: ${res.status}`);
  const body = (await res.json()) as { consentVersion?: unknown; privacy?: unknown };
  if (typeof body.consentVersion !== "number") throw new Error("no consent version");
  const p = (
    typeof body.privacy === "object" && body.privacy !== null ? body.privacy : {}
  ) as Record<string, unknown>;
  const days = p.backupDays;
  return {
    version: body.consentVersion,
    operator: text(p.operator),
    contact: text(p.contact),
    location: text(p.location),
    backupDays: typeof days === "number" && Number.isInteger(days) && days >= 0 ? days : null,
  };
}

function Row({
  icon: Icon,
  title,
  children,
}: {
  icon: LucideIcon;
  title: string;
  children: ReactNode;
}) {
  return (
    <li className="flex items-start gap-3 px-4 py-3">
      <Icon aria-hidden className="mt-0.5 size-6 shrink-0 text-muted-foreground" />
      <div className="min-w-0">
        <p className="font-semibold">{title}</p>
        <p className="text-(length:--text-secondary) text-muted-foreground">{children}</p>
      </div>
    </li>
  );
}

// The instance's privacy notice, asked before any sign-in, or when the server refuses the sync of
// an account that never agreed. « J'accepte » keeps the tap on this device (version and time) for
// `onAccept` to go on; « Refuser » keeps nothing.
export function Consent({
  origin,
  account,
  onAccept,
  onRefuse,
}: {
  origin: string;
  account?: string;
  onAccept: () => void;
  onRefuse: () => void;
}) {
  const { t } = useTranslation();
  const top = useRef<HTMLElement>(null);
  const [notice, setNotice] = useState<Notice | "failed" | null>(null);
  useEffect(() => {
    let current = true;
    readNotice(origin).then(
      (n) => current && setNotice(n),
      () => current && setNotice("failed"),
    );
    return () => {
      current = false;
    };
  }, [origin]);
  // The screen replaces the one before: focus starts at its title.
  useEffect(() => top.current?.querySelector("h1")?.focus(), []);
  const unset = t("consent.unset");
  const n = notice === "failed" ? null : notice;

  function agree() {
    if (!n) return;
    keepConsent(origin, n.version, new Date().toISOString(), account);
    onAccept();
  }

  return (
    <section ref={top} aria-label={t("consent.title")} className="flex flex-col gap-4">
      <PageHeader title={t("consent.title")} />
      {notice === "failed" && <p role="alert">{t("consent.unreachable")}</p>}
      {n && (
        <>
          <div className={`flex items-start gap-3 px-4 py-3 ${groupSurface}`}>
            <Server aria-hidden className="mt-0.5 size-6 shrink-0 text-muted-foreground" />
            <div className="min-w-0 break-words">
              <p className="font-semibold">{new URL(origin).host}</p>
              <p className="text-(length:--text-secondary) text-muted-foreground">
                {n.operator ? t("consent.operator", { name: n.operator }) : unset}
                {n.contact && ` · ${n.contact}`}
              </p>
            </div>
          </div>
          <p className="px-4 text-(length:--text-secondary) text-muted-foreground">
            {t("consent.intro")}
          </p>
          <ul className={groupCard}>
            <Row icon={Heart} title={t("consent.whatTitle")}>
              {t("consent.what")}
            </Row>
            <Row icon={Eye} title={t("consent.whoTitle")}>
              {t("consent.who")}
            </Row>
            <Row icon={MapPin} title={t("consent.whereTitle")}>
              {n.location ?? unset}
            </Row>
            <Row icon={Clock} title={t("consent.howLongTitle")}>
              {n.backupDays === null
                ? `${t("consent.howLong")} ${unset}`
                : t("consent.howLongBackups", { count: n.backupDays })}
            </Row>
            <Row icon={ShieldCheck} title={t("consent.rightsTitle")}>
              {t("consent.rights")}
            </Row>
          </ul>
          <a
            href={isNative() ? `${origin}/privacy` : "/privacy"}
            target="_blank"
            rel="noreferrer"
            className={`flex min-h-11 items-center gap-3 px-4 py-3 ${groupSurface}`}
          >
            <Hand aria-hidden className="size-6 shrink-0 text-muted-foreground" />
            <span className="min-w-0 flex-1">
              <span className="block font-semibold">{t("consent.privacy")}</span>
              <span className="block text-(length:--text-secondary) text-muted-foreground">
                {t("consent.privacyHint")}
              </span>
            </span>
            <ArrowUpRight aria-hidden className="size-5 shrink-0 text-muted-foreground" />
          </a>
        </>
      )}
      <Button type="button" disabled={!n} busy={notice === null} onClick={agree}>
        {t("consent.accept")}
      </Button>
      <Button type="button" variant="text" onClick={onRefuse} className="self-center">
        {t("consent.refuse")}
      </Button>
    </section>
  );
}

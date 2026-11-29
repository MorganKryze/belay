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
import { STORED_DATA } from "@belay/shared/sync/stored";
import { PageHeader } from "@/components/page-header";
import { groupCard, groupSurface } from "@/components/surfaces";
import { Button } from "@/components/ui/button";
import { keepConsent } from "@/lib/consent";
import { isNative } from "@/lib/platform";

// What an instance tells about itself before anyone signs in (`/api/instance`).
export type Notice = {
  version: number;
  operatorName: string | null;
  operator: string | null;
  contact: string | null;
  support: string | null;
  location: string | null;
  backupDays: number | null;
  sessionTtlDays: number | null;
  sessionMaxDays: number | null;
};

const text = (v: unknown): string | null => (typeof v === "string" && v.trim() !== "" ? v : null);

// Asked of the instance named, never of the stored one: in the app, the address is not kept until
// the person has agreed.
export async function readNotice(origin: string): Promise<Notice> {
  const res = await fetch(isNative() ? `${origin}/api/instance` : "/api/instance", {
    credentials: isNative() ? "omit" : "same-origin",
  });
  if (!res.ok) throw new Error(`GET /api/instance: ${res.status}`);
  const body = (await res.json()) as { consentVersion?: unknown; privacy?: unknown };
  if (typeof body.consentVersion !== "number") throw new Error("no consent version");
  const p = (
    typeof body.privacy === "object" && body.privacy !== null ? body.privacy : {}
  ) as Record<string, unknown>;
  const days = (v: unknown, min: number) =>
    typeof v === "number" && Number.isInteger(v) && v >= min ? v : null;
  return {
    version: body.consentVersion,
    operatorName: text(p.operatorName),
    operator: text(p.operator),
    contact: text(p.contact),
    support: text(p.support),
    location: text(p.location),
    backupDays: days(p.backupDays, 0),
    sessionTtlDays: days(p.sessionTtlDays, 1),
    sessionMaxDays: days(p.sessionMaxDays, 1),
  };
}

// One plain address: nothing in it can add a recipient, a header or a field when it opens as a link.
export const ADDRESS = /^[^\s@:/?#,;%&=<>"]+@[^\s@:/?#,;%&=<>"]+\.[^\s@:/?#,;%&=<>".]+$/;

// Plain as written: no control or format character, and no look-alike that normalises to one of
// the characters above (a full-width comma or @).
export const plainAddress = (address: string): boolean =>
  ADDRESS.test(address) &&
  !/[\p{Cc}\p{Cf}]/u.test(address) &&
  address === address.normalize("NFKC");

// A contact as the server serves it: a mailto: address or an https URL. Read again here, since the
// app's instance is whatever was typed: any other scheme is no link, and is shown as plain text.
export function parseContact(value: string): { href: string; label: string; web: boolean } | null {
  let url: URL;
  try {
    url = new URL(value);
  } catch {
    return null;
  }
  if (url.protocol === "mailto:") {
    try {
      const label = decodeURIComponent(url.pathname);
      if (url.search !== "" || url.hash !== "" || !plainAddress(label)) return null;
      return { href: url.href, label, web: false };
    } catch {
      return null; // a malformed escape (mailto:%E0) stays plain text
    }
  }
  if (
    url.protocol === "https:" &&
    url.hostname !== "" &&
    url.username === "" &&
    url.password === ""
  )
    return {
      href: url.href,
      label: `${url.host}${url.pathname === "/" ? "" : url.pathname}`,
      web: true,
    };
  return null;
}

export function Contact({ value }: { value: string }) {
  const { t } = useTranslation();
  const link = parseContact(value);
  if (link === null) return <>{value}</>;
  return (
    <a
      href={link.href}
      rel="noopener noreferrer"
      {...(link.web && { target: "_blank" })}
      className="text-primary underline dark:text-primary-ink"
    >
      {link.label}
      {link.web && <span className="sr-only"> {t("consent.newTab")}</span>}
    </a>
  );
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
        <div className="text-(length:--text-secondary) text-muted-foreground">{children}</div>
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
  back,
  onAccept,
  onRefuse,
}: {
  origin: string;
  account?: string;
  // A way back of the page's own, for a screen an installed app cannot leave by the browser's.
  back?: ReactNode;
  // Either may return a promise: the screen shows it working, and a failed one says so.
  onAccept: () => void | Promise<void>;
  onRefuse: () => void | Promise<void>;
}) {
  const { t } = useTranslation();
  const top = useRef<HTMLElement>(null);
  const [notice, setNotice] = useState<Notice | "failed" | null>(null);
  const [asked, setAsked] = useState(0);
  const [acting, setActing] = useState<"accept" | "refuse" | null>(null);
  const [refuseFailed, setRefuseFailed] = useState(false);
  useEffect(() => {
    let current = true;
    setNotice(null);
    readNotice(origin).then(
      (n) => current && setNotice(n),
      () => current && setNotice("failed"),
    );
    return () => {
      current = false;
    };
  }, [origin, asked]);
  // The screen replaces the one before: focus starts at its title.
  useEffect(() => top.current?.querySelector("h1")?.focus(), []);
  const unset = t("consent.unset");
  const n = notice === "failed" ? null : notice;

  async function agree() {
    if (!n || acting) return;
    keepConsent(origin, n.version, new Date().toISOString(), account);
    setActing("accept");
    try {
      await onAccept();
    } finally {
      setActing(null);
    }
  }

  async function decline() {
    if (acting) return;
    setActing("refuse");
    setRefuseFailed(false);
    try {
      await onRefuse();
    } catch {
      setRefuseFailed(true);
    } finally {
      setActing(null);
    }
  }

  return (
    <section ref={top} aria-label={t("consent.title")} className="flex flex-col gap-4">
      <PageHeader title={t("consent.title")} back={back} focusFallback />
      {notice === "failed" && (
        <div className="flex flex-col items-start gap-2">
          <p role="alert">{t("consent.unreachable")}</p>
          <Button type="button" variant="secondary" onClick={() => setAsked((k) => k + 1)}>
            {t("consent.retry")}
          </Button>
        </div>
      )}
      {n && (
        <>
          <div className={`flex items-start gap-3 px-4 py-3 ${groupSurface}`}>
            <Server aria-hidden className="mt-0.5 size-6 shrink-0 text-muted-foreground" />
            <div className="min-w-0 break-words">
              <p className="font-semibold">{new URL(origin).host}</p>
              <p className="text-(length:--text-secondary) text-muted-foreground">
                {t("consent.operator", { name: n.operatorName ?? unset })}
              </p>
              {/* How to reach the controller, then the privacy contact, each on its own line. */}
              {[...new Set([n.operator, n.contact])].map(
                (reach) =>
                  reach && (
                    <p key={reach} className="text-(length:--text-secondary)">
                      <Contact value={reach} />
                    </p>
                  ),
              )}
            </div>
          </div>
          <p className="px-4 text-(length:--text-secondary) text-muted-foreground">
            {t("consent.intro")}
          </p>
          <ul className={groupCard}>
            <Row icon={Heart} title={t("consent.whatTitle")}>
              {/* The privacy page's own list, so the two can never say different things. */}
              <ul
                aria-label={t("consent.whatTitle")}
                className="flex list-disc flex-col gap-1 pl-5"
              >
                {STORED_DATA.map((kind) => (
                  <li key={kind}>{t(`privacy.stored.${kind}`)}</li>
                ))}
              </ul>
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
            rel="noopener noreferrer"
            className={`flex min-h-11 items-center gap-3 px-4 py-3 ${groupSurface}`}
          >
            <Hand aria-hidden className="size-6 shrink-0 text-muted-foreground" />
            <span className="min-w-0 flex-1">
              <span className="block font-semibold">
                {t("consent.privacy")}
                <span className="sr-only"> {t("consent.newTab")}</span>
              </span>
              <span className="block text-(length:--text-secondary) text-muted-foreground">
                {t("consent.privacyHint")}
              </span>
            </span>
            <ArrowUpRight aria-hidden className="size-5 shrink-0 text-muted-foreground" />
          </a>
        </>
      )}
      {refuseFailed && <p role="alert">{t("consent.refuseFailed")}</p>}
      <Button
        type="button"
        disabled={!n || acting !== null}
        busy={notice === null || acting === "accept"}
        onClick={() => void agree()}
      >
        {t("consent.accept")}
      </Button>
      <Button
        type="button"
        variant="text"
        disabled={acting !== null}
        busy={acting === "refuse"}
        onClick={() => void decline()}
        className="self-center"
      >
        {t("consent.refuse")}
      </Button>
    </section>
  );
}

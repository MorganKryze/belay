import { STORED_DATA } from "@belay/shared/sync/stored";
import {
  ArrowUpRight,
  AtSign,
  Hand,
  MessageCircleWarning,
  User,
  type LucideIcon,
} from "lucide-react";
import { Link } from "@tanstack/react-router";
import { type ReactNode, useEffect, useId, useRef, useState } from "react";
import { useTranslation } from "react-i18next";
import { Contact, type Notice, parseContact, readNotice } from "@/components/consent";
import { PageHeader } from "@/components/page-header";
import { groupCard } from "@/components/surfaces";
import { Button } from "@/components/ui/button";
import { consentOrigin } from "@/lib/consent";

// The instance's settings for its public pages, read signed out. Everything else on these pages is
// the app's own text, so a failed read leaves them readable, with a way to ask again.
export function usePublicNotice() {
  const origin = consentOrigin() ?? window.location.origin;
  const [notice, setNotice] = useState<Notice | null>(null);
  // Each failure counts, so a second one shows a new alert and is announced again.
  const [failures, setFailures] = useState(0);
  const [asking, setAsking] = useState(true);
  const [asked, setAsked] = useState(0);
  const top = useRef<HTMLDivElement>(null);
  useEffect(() => {
    let current = true;
    setAsking(true);
    readNotice(origin).then(
      (n) => {
        if (!current) return;
        setNotice(n);
        setAsking(false);
        // Read after « Réessayer »: focus goes back to the page's title, the button being gone.
        if (asked > 0) top.current?.querySelector("h1")?.focus();
      },
      () => {
        if (!current) return;
        setFailures((k) => k + 1);
        setAsking(false);
      },
    );
    return () => {
      current = false;
    };
  }, [origin, asked]);
  return {
    top,
    host: new URL(origin).host,
    // `undefined` while nothing is read: the page claims nothing about the instance.
    n: notice ?? undefined,
    unreachable:
      notice === null && failures > 0 ? (
        <Unreachable key={failures} asking={asking} onRetry={() => setAsked((k) => k + 1)} />
      ) : null,
  };
}

function Unreachable({ asking, onRetry }: { asking: boolean; onRetry: () => void }) {
  const { t } = useTranslation();
  return (
    <div className="flex flex-col items-start gap-2">
      <p role="alert">{t("consent.unreachable")}</p>
      <Button type="button" variant="secondary" busy={asking} disabled={asking} onClick={onRetry}>
        {t("consent.retry")}
      </Button>
    </div>
  );
}

export function Section({ title, children }: { title: string; children: ReactNode }) {
  const id = useId();
  return (
    <section aria-labelledby={id} className="flex flex-col gap-2">
      <h2 id={id} className="text-title-card">
        {title}
      </h2>
      {children}
    </section>
  );
}

export function InfoRow({
  icon: Icon,
  title,
  external,
  children,
}: {
  icon: LucideIcon;
  title: ReactNode;
  external?: boolean;
  children: ReactNode;
}) {
  return (
    <li className="flex min-h-11 items-start gap-3 px-4 py-3">
      <Icon aria-hidden className="mt-0.5 size-6 shrink-0 text-muted-foreground" />
      <div className="min-w-0 flex-1 break-words">
        <p className="font-semibold">{title}</p>
        <p className="text-(length:--text-secondary) text-muted-foreground">{children}</p>
      </div>
      {external && (
        <ArrowUpRight aria-hidden className="mt-0.5 size-5 shrink-0 text-muted-foreground" />
      )}
    </li>
  );
}

// One of the instance's settings as a row: its value as the title and what it is below, or, unset,
// what it is and that the operator did not give it. Nothing while the settings are not read.
export function SettingRow({
  icon,
  label,
  value,
  contact,
}: {
  icon: LucideIcon;
  label: string;
  value: string | null | undefined;
  contact?: boolean;
}) {
  const { t } = useTranslation();
  if (value === undefined)
    return (
      <InfoRow icon={icon} title={label}>
        {null}
      </InfoRow>
    );
  if (value === null)
    return (
      <InfoRow icon={icon} title={label}>
        {t("consent.unset")}
      </InfoRow>
    );
  return (
    <InfoRow
      icon={icon}
      title={contact ? <Contact value={value} /> : value}
      external={contact === true && parseContact(value) !== null}
    >
      {label}
    </InfoRow>
  );
}

function Bullets({ label, items }: { label?: string; items: ReactNode[] }) {
  return (
    <ul aria-label={label} className="flex list-disc flex-col gap-1.5 pl-6">
      {items.map((item, i) => (
        <li key={i}>{item}</li>
      ))}
    </ul>
  );
}

// The instance's privacy page, public and in the app's languages; its values come from the
// instance (`/api/instance`), never from the repository, and are shown as text.
export function PrivacyPage() {
  const { t } = useTranslation();
  const { top, host, n, unreachable } = usePublicNotice();
  const unset = t("consent.unset");
  return (
    <div ref={top} className="flex flex-col gap-5 break-words">
      <PageHeader title={t("privacy.title")} focusFallback />
      <p className="text-muted-foreground">{t("privacy.intro", { host })}</p>
      {unreachable}
      <Section title={t("privacy.whoRunsTitle")}>
        <ul className={groupCard}>
          <SettingRow icon={User} label={t("privacy.operator")} value={n?.operatorName} />
          <SettingRow
            icon={AtSign}
            label={t("privacy.operatorContact")}
            value={n?.operator}
            contact
          />
          <SettingRow icon={Hand} label={t("privacy.contact")} value={n?.contact} contact />
          <SettingRow
            icon={MessageCircleWarning}
            label={t("privacy.support")}
            value={n?.support}
            contact
          />
        </ul>
      </Section>
      <Section title={t("privacy.storedTitle")}>
        <Bullets
          label={t("privacy.storedTitle")}
          items={STORED_DATA.map((kind) => t(`privacy.stored.${kind}`))}
        />
      </Section>
      <Section title={t("privacy.whyTitle")}>
        <p>{t("privacy.why")}</p>
      </Section>
      <Section title={t("privacy.whereTitle")}>
        <Bullets
          items={[
            n && t("privacy.where", { place: n.location ?? unset }),
            t("privacy.keptAccount"),
            n &&
              (n.sessionTtlDays === null || n.sessionMaxDays === null
                ? `${t("privacy.keptSessionTitle")} ${unset}`
                : t("privacy.keptSession", { ttl: n.sessionTtlDays, max: n.sessionMaxDays })),
            n &&
              t("privacy.backups", {
                value:
                  n.backupDays === null ? unset : t("privacy.backupDays", { count: n.backupDays }),
              }),
          ].filter(Boolean)}
        />
      </Section>
      <Section title={t("privacy.whoSeesTitle")}>
        <p>{t("privacy.whoSees")}</p>
      </Section>
      <Section title={t("privacy.rightsTitle")}>
        <Bullets
          items={[
            t("privacy.rightExport"),
            t("privacy.rightImport"),
            t("privacy.rightDelete"),
            t("privacy.rightWrite"),
          ]}
        />
        <Link
          to="/delete-account"
          className="flex min-h-11 items-center self-start text-primary underline dark:text-primary-ink"
        >
          {t("privacy.deleteLink")}
        </Link>
      </Section>
      <Section title={t("privacy.appsTitle")}>
        <p>{t("privacy.apps")}</p>
      </Section>
    </div>
  );
}

import { Hand, MessageCircleWarning, User, type LucideIcon } from "lucide-react";
import { type ReactNode, useEffect, useId, useState } from "react";
import { useTranslation } from "react-i18next";
import { Contact, type Notice, readNotice } from "@/components/consent";
import { PageHeader } from "@/components/page-header";
import { groupCard } from "@/components/surfaces";
import { Button } from "@/components/ui/button";
import { consentOrigin } from "@/lib/consent";

// The server's session defaults (SESSION_TTL_DAYS, SESSION_MAX_DAYS): `/api/instance` does not
// serve an operator's own values, so the page states the defaults.
const SESSION_TTL_DAYS = 30;
const SESSION_MAX_DAYS = 90;

// The instance's settings for its public pages, read signed out. Everything else on these pages is
// the app's own text, so a failed read leaves them readable, with a way to ask again.
export function usePublicNotice() {
  const origin = consentOrigin() ?? window.location.origin;
  const [notice, setNotice] = useState<Notice | "failed" | null>(null);
  const [asked, setAsked] = useState(0);
  useEffect(() => {
    let current = true;
    readNotice(origin).then(
      (n) => current && setNotice(n),
      () => current && setNotice("failed"),
    );
    return () => {
      current = false;
    };
  }, [origin, asked]);
  return { origin, notice, retry: () => setAsked((k) => k + 1) };
}

// While the settings load, nothing is claimed; once read, an unset one says so.
export function Setting({
  value,
  children,
}: {
  value: string | null | undefined;
  children?: (v: string) => ReactNode;
}) {
  const { t } = useTranslation();
  if (value === undefined) return null;
  if (value === null) return <>{t("consent.unset")}</>;
  return <>{children ? children(value) : value}</>;
}

export function Unreachable({ onRetry }: { onRetry: () => void }) {
  const { t } = useTranslation();
  return (
    <div className="flex flex-col items-start gap-2">
      <p role="alert">{t("consent.unreachable")}</p>
      <Button type="button" variant="secondary" onClick={onRetry}>
        {t("consent.retry")}
      </Button>
    </div>
  );
}

export function Section({ title, children }: { title: string; children: ReactNode }) {
  const id = useId();
  return (
    <section aria-labelledby={id} className="flex flex-col gap-2">
      <h2 id={id} className="text-section">
        {title}
      </h2>
      {children}
    </section>
  );
}

export function InfoRow({
  icon: Icon,
  title,
  children,
}: {
  icon: LucideIcon;
  title: ReactNode;
  children: ReactNode;
}) {
  return (
    <li className="flex min-h-11 items-start gap-3 px-4 py-3">
      <Icon aria-hidden className="mt-0.5 size-6 shrink-0 text-muted-foreground" />
      <div className="min-w-0 break-words">
        <p className="font-semibold">{title}</p>
        <p className="text-(length:--text-secondary) text-muted-foreground">{children}</p>
      </div>
    </li>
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
  const { origin, notice, retry } = usePublicNotice();
  const n = notice === null || notice === "failed" ? undefined : notice;
  const contact = (v: string) => <Contact value={v} />;
  return (
    <div className="flex flex-col gap-5 break-words">
      <PageHeader title={t("privacy.title")} focusFallback />
      <p className="text-muted-foreground">{t("privacy.intro", { host: new URL(origin).host })}</p>
      {notice === "failed" && <Unreachable onRetry={retry} />}
      <Section title={t("privacy.whoRunsTitle")}>
        <ul className={groupCard}>
          <InfoRow icon={User} title={<Setting value={n?.operator}>{contact}</Setting>}>
            {t("privacy.operator")}
          </InfoRow>
          <InfoRow icon={Hand} title={<Setting value={n?.contact}>{contact}</Setting>}>
            {t("privacy.contact")}
          </InfoRow>
          <InfoRow icon={MessageCircleWarning} title={t("privacy.support")}>
            <Setting value={n?.support}>{contact}</Setting>
          </InfoRow>
        </ul>
      </Section>
      <Section title={t("privacy.storedTitle")}>
        <Bullets
          label={t("privacy.storedTitle")}
          items={[
            t("privacy.storedIdentity"),
            t("privacy.storedRecords"),
            t("privacy.storedConsent"),
          ]}
        />
      </Section>
      <Section title={t("privacy.whyTitle")}>
        <p>{t("privacy.why")}</p>
      </Section>
      <Section title={t("privacy.whereTitle")}>
        <Bullets
          items={[
            n && t("privacy.where", { place: n.location ?? t("consent.unset") }),
            t("privacy.keptAccount"),
            t("privacy.keptSession", { ttl: SESSION_TTL_DAYS, max: SESSION_MAX_DAYS }),
            n &&
              t("privacy.backups", {
                value:
                  n.backupDays === null
                    ? t("consent.unset")
                    : t("privacy.backupDays", { count: n.backupDays }),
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
      </Section>
      <Section title={t("privacy.appsTitle")}>
        <p>{t("privacy.apps")}</p>
      </Section>
    </div>
  );
}

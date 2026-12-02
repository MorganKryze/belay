import { AtSign, Globe, MessageCircleWarning, Smartphone, TabletSmartphone } from "lucide-react";
import { Link } from "@tanstack/react-router";
import { useTranslation } from "react-i18next";
import { PageHeader } from "@/components/page-header";
import { groupCard } from "@/components/surfaces";
import { InfoRow, Section, SettingRow, usePublicNotice } from "./privacy";

// The project's iPhone test build, the same for every instance: null until it is distributed. A
// plain link, never fetched.
export const IPHONE_TEST_URL: string | null = null;
export const ISSUES_URL = "https://github.com/MorganKryze/belay/issues";
const ANDROID_SOURCE_URL = "https://github.com/MorganKryze/belay/blob/main/apps/mobile/README.md";

const textLink = "inline-flex min-h-11 items-center text-primary underline dark:text-primary-ink";

function ExternalLink({ href, children }: { href: string; children: string }) {
  const { t } = useTranslation();
  return (
    <a href={href} target="_blank" rel="noopener noreferrer" className={textLink}>
      {children}
      <span className="sr-only"> {t("consent.newTab")}</span>
    </a>
  );
}

export function IphoneWay({ url = IPHONE_TEST_URL }: { url?: string | null }) {
  const { t } = useTranslation();
  return (
    <InfoRow icon={Smartphone} title={t("join.iphoneTitle")}>
      {url === null ? (
        t("join.iphoneNotYet")
      ) : (
        <>
          {t("join.iphoneSteps")} <ExternalLink href={url}>{t("join.iphoneLink")}</ExternalLink>
        </>
      )}
    </InfoRow>
  );
}

// How a person joins this instance, public and in the app's languages. The instance's values come
// from `/api/instance` and are shown as text; the rest is the app's own and stays readable when
// the instance cannot be read.
export function JoinPage() {
  const { t } = useTranslation();
  const { top, host, n, unreachable } = usePublicNotice();
  const unset = t("consent.unset");
  const invite = n && (n.support ?? n.operator);
  const report = n && (n.support ?? n.operator);
  return (
    <div ref={top} className="flex flex-col gap-5 break-words">
      <PageHeader title={t("join.title")} focusFallback />
      <p className="text-muted-foreground">
        {t("join.lead")}
        {n &&
          ` ${
            n.operatorName === null
              ? `${t("join.hostedByTitle")} ${unset}`
              : t("join.hostedBy", { operator: n.operatorName })
          }`}
      </p>
      {unreachable}
      {n && (
        <Section title={t("join.accountTitle")}>
          <p>
            {invite
              ? t("join.askOperator", { operator: n.operatorName ?? t("join.theOperator") })
              : t("join.askSender")}
          </p>
          {invite && (
            <ul className={groupCard}>
              <SettingRow icon={AtSign} label={t("join.inviteContact")} value={invite} contact />
            </ul>
          )}
        </Section>
      )}
      <Section title={t("join.waysTitle")}>
        <ul className={groupCard}>
          <InfoRow icon={Globe} title={t("join.browserTitle")}>
            {t("join.browser", { host })}
          </InfoRow>
          <IphoneWay />
          <InfoRow icon={TabletSmartphone} title={t("join.androidTitle")}>
            {t("join.android")}{" "}
            <ExternalLink href={ANDROID_SOURCE_URL}>{t("join.androidSource")}</ExternalLink>
          </InfoRow>
        </ul>
      </Section>
      <Section title={t("join.beforeTitle")}>
        <ul className="flex list-disc flex-col gap-1.5 pl-6">
          {n && <li>{t("join.where", { place: n.location ?? unset })}</li>}
          {n && (
            <li>
              {n.backupDays === null
                ? `${t("join.backupsTitle")} ${unset}`
                : t("join.backups", { count: n.backupDays })}
            </li>
          )}
          <li>{t("join.adminCanRead")}</li>
          <li>{t("join.yourData")}</li>
        </ul>
        <div className="flex flex-wrap gap-x-5">
          <Link to="/privacy" className={textLink}>
            {t("privacy.title")}
          </Link>
          <Link to="/delete-account" className={textLink}>
            {t("deleteAccount.title")}
          </Link>
        </div>
      </Section>
      <Section title={t("join.problemTitle")}>
        <p>{t("join.inApp")}</p>
        {n && report && (
          <ul className={groupCard}>
            <SettingRow
              icon={MessageCircleWarning}
              label={t(n.support ? "privacy.support" : "privacy.operatorContact")}
              value={report}
              contact
            />
          </ul>
        )}
        <ExternalLink href={ISSUES_URL}>{t("join.issues")}</ExternalLink>
      </Section>
    </div>
  );
}

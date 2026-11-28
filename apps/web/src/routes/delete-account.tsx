import { File, Hand, HardDrive, Heart, ScrollText, Server, Smartphone } from "lucide-react";
import { useTranslation } from "react-i18next";
import { PageHeader } from "@/components/page-header";
import { groupCard } from "@/components/surfaces";
import { InfoRow, Section, SettingRow, usePublicNotice } from "./privacy";

// How to delete an account on this instance, public: what goes at once (the server deletes every
// row and ends the sessions; a device still signed in learns it from a 410 and erases its copy),
// what stays, and whom to write to when one can no longer sign in.
export function DeleteAccountPage() {
  const { t } = useTranslation();
  const { top, n, unreachable } = usePublicNotice();
  // Whoever can delete the account for a person locked out: the privacy contact, else the
  // operator, else support.
  const locked = n && (n.contact ?? n.operator ?? n.support);
  return (
    <div ref={top} className="flex flex-col gap-5 break-words">
      <PageHeader title={t("deleteAccount.title")} focusFallback />
      <p className="text-muted-foreground">{t("deleteAccount.intro")}</p>
      {unreachable}
      <Section title={t("deleteAccount.howTitle")}>
        <ul className={groupCard}>
          <InfoRow icon={Smartphone} title={t("deleteAccount.apps")}>
            {t("deleteAccount.appsPath")}
          </InfoRow>
        </ul>
        <p className="px-4 text-(length:--text-secondary) text-muted-foreground">
          {t("deleteAccount.exportFirst")}
        </p>
      </Section>
      <Section title={t("deleteAccount.erasedTitle")}>
        <ul className={groupCard}>
          <InfoRow icon={Server} title={t("deleteAccount.records")}>
            {t("deleteAccount.recordsList")}
          </InfoRow>
          <InfoRow icon={Smartphone} title={t("deleteAccount.sessions")}>
            {t("deleteAccount.sessionsHint")}
            {typeof n?.sessionTtlDays === "number" &&
              ` ${t("deleteAccount.offline", { count: n.sessionTtlDays })}`}
          </InfoRow>
        </ul>
      </Section>
      <Section title={t("deleteAccount.staysTitle")}>
        <ul className={groupCard}>
          <InfoRow icon={HardDrive} title={t("deleteAccount.backups")}>
            {n &&
              (n.backupDays === null
                ? t("consent.unset")
                : t("deleteAccount.backupDays", { count: n.backupDays }))}
          </InfoRow>
          <InfoRow icon={ScrollText} title={t("deleteAccount.log")}>
            {t("deleteAccount.logHint")}
          </InfoRow>
          <InfoRow icon={Heart} title={t("deleteAccount.health")}>
            {t("deleteAccount.healthHint")}
          </InfoRow>
          <InfoRow icon={File} title={t("deleteAccount.files")}>
            {t("deleteAccount.filesHint")}
          </InfoRow>
        </ul>
      </Section>
      <Section title={t("deleteAccount.lockedTitle")}>
        <ul className={groupCard}>
          <SettingRow icon={Hand} label={t("deleteAccount.locked")} value={locked} contact />
        </ul>
      </Section>
    </div>
  );
}

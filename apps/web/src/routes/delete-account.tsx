import { File, Hand, HardDrive, Heart, Server, Smartphone } from "lucide-react";
import { useTranslation } from "react-i18next";
import { Contact } from "@/components/consent";
import { PageHeader } from "@/components/page-header";
import { groupCard } from "@/components/surfaces";
import { InfoRow, Section, Setting, Unreachable, usePublicNotice } from "./privacy";

// How to delete an account on this instance, public: what goes at once (the server deletes every
// row and ends the sessions; another device learns it from a 410 and erases its copy), what stays,
// and whom to write to when one can no longer sign in.
export function DeleteAccountPage() {
  const { t } = useTranslation();
  const { notice, retry } = usePublicNotice();
  const n = notice === null || notice === "failed" ? undefined : notice;
  return (
    <div className="flex flex-col gap-5 break-words">
      <PageHeader title={t("deleteAccount.title")} focusFallback />
      <p className="text-muted-foreground">{t("deleteAccount.intro")}</p>
      {notice === "failed" && <Unreachable onRetry={retry} />}
      <Section title={t("deleteAccount.howTitle")}>
        <ul className={groupCard}>
          <InfoRow icon={Smartphone} title={t("deleteAccount.apps")}>
            {t("deleteAccount.appsPath")}
          </InfoRow>
          <InfoRow icon={Server} title={t("deleteAccount.web")}>
            {t("deleteAccount.webPath")}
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
          <InfoRow
            icon={Hand}
            title={<Setting value={n?.contact}>{(v) => <Contact value={v} />}</Setting>}
          >
            {t("deleteAccount.locked")}
          </InfoRow>
        </ul>
      </Section>
    </div>
  );
}

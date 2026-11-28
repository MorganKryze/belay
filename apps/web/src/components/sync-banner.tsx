import { Link, useLocation } from "@tanstack/react-router";
import { CircleAlert, CircleArrowUp } from "lucide-react";
import { useTranslation } from "react-i18next";
import { Button } from "@/components/ui/button";
import { useOnline } from "@/lib/online";
import { type OpenAccount, usePending, useRejected, useSyncStatus } from "@/sync/account";

const box = "flex animate-drop-in items-start gap-2.5 rounded-field p-3 text-sm";

// Nothing when everything is sent, or offline with nothing waiting (§4.6). Mounted for good, so
// a screen reader hears it appear.
export function SyncBanner({ account }: { account: OpenAccount }) {
  const { t } = useTranslation();
  const status = useSyncStatus(account);
  const online = useOnline();
  const pending = usePending(account).data ?? { weighings: 0, total: 0 };
  const rejected = useRejected(account).data?.length ?? 0;
  const { pathname } = useLocation();
  const count = pending.total;
  // Weigh-ins alone are said as weigh-ins; anything else waiting makes them entries.
  const what = pending.weighings === count ? "" : "Entries";
  const kind =
    status === "consent"
      ? "consent"
      : status === "instance-ahead" || status === "instance-behind"
        ? "version"
        : status === "expired" && count > 0
          ? "expired"
          : status === "failed" && count > 0
            ? "failed"
            : (status === "offline" || !online) && count > 0
              ? "offline"
              : rejected > 0
                ? "rejected"
                : null;
  // Kept mounted so a change is announced; with nothing to say it takes back one of the 16 px gaps
  // the screens put around it, so the blocks on either side sit as if it were not there.
  return (
    <div role="status" className="empty:-mt-4">
      {kind === "offline" && (
        <div className={`${box} bg-track`}>
          <CircleArrowUp aria-hidden className="mt-px size-5 shrink-0" />
          <p>
            <b>{t("sync.offlineTitle")}</b> {t(`sync.offline${what}`, { count })}
          </p>
        </div>
      )}
      {kind === "expired" && (
        <div className={`${box} bg-primary-soft`}>
          <CircleAlert aria-hidden className="mt-px size-5 shrink-0" />
          <div className="flex flex-col items-start gap-2">
            <p>
              <b>{t("sync.expiredTitle")}</b> {t(`sync.expired${what}`, { count })}
            </p>
            {/* Neutral: the notice sits above the screen's own next action, which keeps the blue. */}
            <Button asChild variant="secondary">
              <a href={`/auth/login?returnTo=${encodeURIComponent(pathname)}`}>
                {t("sync.reconnect")}
              </a>
            </Button>
          </div>
        </div>
      )}
      {kind === "consent" && pathname !== "/consent" && (
        <div className={`${box} bg-primary-soft`}>
          <CircleAlert aria-hidden className="mt-px size-5 shrink-0" />
          <div className="flex flex-col items-start gap-2">
            <p>
              <b>{t("sync.consentTitle")}</b> {t("sync.consent")}
            </p>
            <Button asChild variant="secondary">
              <Link to="/consent" search={{ returnTo: pathname }}>
                {t("sync.consentLink")}
              </Link>
            </Button>
          </div>
        </div>
      )}
      {kind === "version" && (
        <div className={`${box} bg-primary-soft`}>
          <CircleAlert aria-hidden className="mt-px size-5 shrink-0" />
          <p>{t(status === "instance-ahead" ? "sync.instanceAhead" : "sync.instanceBehind")}</p>
        </div>
      )}
      {kind === "rejected" && (
        <div className={`${box} bg-track`}>
          <CircleAlert aria-hidden className="mt-px size-5 shrink-0" />
          <p>
            {t("sync.rejected")}{" "}
            <Link to="/settings" className="font-semibold whitespace-nowrap text-primary underline">
              {t("sync.rejectedLink")}
            </Link>
          </p>
        </div>
      )}
      {kind === "failed" && (
        <div className={`${box} bg-track`}>
          <CircleAlert aria-hidden className="mt-px size-5 shrink-0" />
          <div className="flex flex-col items-start gap-2">
            <p>{t("sync.failed")}</p>
            <Button variant="secondary" onClick={() => void account.engine.sync()}>
              {t("sync.retry")}
            </Button>
          </div>
        </div>
      )}
    </div>
  );
}

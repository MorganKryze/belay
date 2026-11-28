import { Link, useLocation } from "@tanstack/react-router";
import { CircleAlert } from "lucide-react";
import { useTranslation } from "react-i18next";
import { groupSurface } from "@/components/surfaces";
import { Button } from "@/components/ui/button";
import { type OpenAccount, useAccount, useSyncStatus } from "@/sync/account";

// An account the server holds no consent for syncs nothing: every screen says so once, from the
// layout, and leads to the notice. Mounted for good, so a screen reader hears it appear.
export function ConsentBanner() {
  const account = useAccount();
  const { pathname } = useLocation();
  return (
    <div role="status" className="empty:hidden">
      {account.kind === "open" && pathname !== "/consent" && (
        <Missing account={account} pathname={pathname} />
      )}
    </div>
  );
}

function Missing({ account, pathname }: { account: OpenAccount; pathname: string }) {
  const { t } = useTranslation();
  if (useSyncStatus(account) !== "consent") return null;
  return (
    // On the card's surface, so the house's grey secondary button reads as a button on it.
    <div className={`flex animate-drop-in items-start gap-2.5 p-3 text-sm ${groupSurface}`}>
      <CircleAlert
        aria-hidden
        className="mt-px size-5 shrink-0 text-primary dark:text-primary-ink"
      />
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
  );
}

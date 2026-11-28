import { useState, useSyncExternalStore } from "react";
import { useTranslation } from "react-i18next";
import { useNavigate, useRouter, useSearch } from "@tanstack/react-router";
import { openWorkout } from "@belay/shared/training/rules";
import { ActionSheet } from "@/components/action-sheet";
import { Consent } from "@/components/consent";
import { logout } from "@/lib/api";
import { consentOrigin, forgetConsent } from "@/lib/consent";
import { isNative } from "@/lib/platform";
import { type OpenAccount, useAccount, useHistory } from "@/sync/account";
import type { SyncStatus } from "@/sync/engine";

// The one way in to a sign-in: every « Se connecter » comes here first, and so does an account the
// server refuses for want of consent. A page of its own, so Back returns to where it was asked.
export function ConsentPage() {
  const { returnTo } = useSearch({ from: "/consent" });
  const account = useAccount();
  const status = useStatus(account);
  const router = useRouter();
  const navigate = useNavigate();
  const back = () => {
    if (router.history.canGoBack()) router.history.back();
    else void navigate({ to: returnTo, replace: true });
  };
  // A run of the sync reads « syncing » until the server answers: the screen it began on stays,
  // so a séance saving a set never swaps the notice (and a sheet over it) for the sign-in's.
  const [refused, setRefused] = useState(false);
  if (status === "consent" && !refused) setRefused(true);
  else if (refused && status !== "consent" && status !== "syncing") setRefused(false);
  // Only an account the server refuses for want of consent agrees as itself; anyone else, an
  // expired session included, signs in after the notice.
  if (account.kind === "open" && (status === "consent" || refused))
    return (
      <ConsentAgain
        account={account}
        onDone={() => void navigate({ to: returnTo, replace: true })}
      />
    );
  const origin = consentOrigin();
  if (origin === null) return null;
  return (
    <Consent
      origin={origin}
      onAccept={async () => {
        if (!isNative())
          return location.assign(`/auth/login?returnTo=${encodeURIComponent(returnTo)}`);
        let result: Awaited<ReturnType<typeof import("@/native/session").signIn>>;
        try {
          const { signIn } = await import("@/native/session");
          result = await signIn(returnTo);
        } catch {
          // The module would not load, or the phone refused to keep the token.
          result = "failed";
        }
        // Not signed in: the tap served only this sign-in, and the next one asks again.
        forgetConsent(origin);
        if (result !== "cancelled") location.assign(`/?signin=${result}`);
      }}
      onRefuse={() => {
        // Nothing of an earlier tap stays behind a refusal.
        forgetConsent(origin);
        back();
      }}
    />
  );
}

// The notice for a signed-in account the server holds no consent for. « J'accepte » keeps it for
// this account and syncs, which sends it first; « Refuser » signs this device out, its entries kept
// here and the account kept on the server. A séance still open is finished first, as before a
// deletion, so signing out never leaves it running on a device nobody is signed in to.
export function ConsentAgain({ account, onDone }: { account: OpenAccount; onDone?: () => void }) {
  const { t } = useTranslation();
  const history = useHistory(account).data;
  const [blocked, setBlocked] = useState(false);
  const origin = consentOrigin();
  if (origin === null) return null;
  return (
    <>
      <Consent
        origin={origin}
        account={account.user.id}
        onAccept={async () => {
          // Sent before the sync's first request; the button waits for the run.
          await account.engine.sync();
          onDone?.();
        }}
        onRefuse={async () => {
          if (
            history &&
            openWorkout(history.workouts, { sets: history.sets, now: new Date() }) !== null
          )
            return setBlocked(true);
          forgetConsent(origin);
          await logout();
        }}
      />
      {blocked && (
        <ActionSheet
          title={t("consent.refuseOpenTitle")}
          body={t("consent.refuseOpenBody")}
          cancel={t("consent.refuseOpenOk")}
          onClose={() => setBlocked(false)}
        />
      )}
    </>
  );
}

// The sync's status, or none while no account is open (hooks cannot be called conditionally).
function useStatus(account: ReturnType<typeof useAccount>): SyncStatus | null {
  const engine = account.kind === "open" ? account.engine : null;
  return useSyncExternalStore(
    (listener) => engine?.subscribe(listener) ?? (() => {}),
    () => engine?.status() ?? null,
  );
}

import type { ISODate } from "@belay/shared/body/dates";
import { inTargetRange } from "@belay/shared/body/target";
import { latestMovingAverage, type Weighing, weeklySummaries } from "@belay/shared/body/weighings";
import { Link, lazyRouteComponent, useNavigate, useSearch } from "@tanstack/react-router";
import { ChevronRight, Scale } from "lucide-react";
import { lazy, Suspense, useEffect, useRef, useState } from "react";
import { useTranslation } from "react-i18next";
import { AvatarLink } from "@/components/avatar";
import { PageHeader } from "@/components/page-header";
import { DomainChip } from "@/components/domain";
import { cardSurface, sectionLabel } from "@/components/surfaces";
import { SyncBanner } from "@/components/sync-banner";
import { TodayCard } from "@/components/today-card";
import { TodaySession } from "@/components/today-session";
import { TrendFigure } from "@/components/trend-figure";
import { Button } from "@/components/ui/button";
import { logout } from "@/lib/api";
import { consentOrigin } from "@/lib/consent";
import { formatWeekday } from "@/lib/format";
import { readHomeTrend, readRangePill } from "@/lib/home-trend";
import { isNative, readInstance } from "@/lib/platform";
import { useToday } from "@/lib/today";
import {
  type OpenAccount,
  useAccount,
  useCloseForgotten,
  useSyncStatus,
  useTarget,
  useWeighings,
} from "@/sync/account";
import { Pending } from "./fallbacks";

// The iPhone app's first launch, before any instance is known; the browser never loads it.
const InstanceSetup = lazyRouteComponent(() => import("@/native/instance-setup"), "InstanceSetup");
// Its sign-in once the instance is known.
const SignInStep = lazyRouteComponent(() => import("@/native/sign-in-step"), "SignInStep");
// The instance's notice, asked before the sign-in, or when the server refuses an account that
// never agreed.
const Consent = lazy(() => import("@/components/consent").then((m) => ({ default: m.Consent })));

// What the server puts in `/?signin=` when a sign-in fails (apps/server/src/auth/routes.ts).
const SIGNIN_FAILURES = ["unavailable", "expired", "failed", "denied"] as const;
type SigninFailure = (typeof SIGNIN_FAILURES)[number];
const isSigninFailure = (v: unknown): v is SigninFailure =>
  (SIGNIN_FAILURES as readonly unknown[]).includes(v);

export function Home() {
  const { t } = useTranslation();
  const { signin } = useSearch({ from: "/" });
  const navigate = useNavigate();
  // Read once: the param is stripped from the URL right below, and the message outlives it.
  const [failure] = useState(() => (isSigninFailure(signin) ? signin : undefined));
  useEffect(() => {
    // Also strips an unknown value. Replaced, not pushed, so Back never returns to it and a
    // reload does not show the message again.
    if (signin !== undefined) {
      void navigate({ to: "/", search: (prev) => ({ ...prev, signin: undefined }), replace: true });
    }
  }, [signin, navigate]);
  const account = useAccount();
  // The browser is served by its instance: « Se connecter » shows its notice first.
  const [asking, setAsking] = useState(false);
  const signIn = useRef<HTMLButtonElement>(null);

  if (account.kind === "open") return <SignedInHome account={account} />;
  if (isNative() && readInstance() === null) {
    return (
      <Suspense fallback={<Pending title={false} />}>
        <InstanceSetup />
      </Suspense>
    );
  }
  // The launch screen covers this wait; past it, the loader. A header now would name the app and a
  // blank avatar, then change to the greeting a moment later.
  if (account.kind === "loading") return <Pending title={false} />;
  if (isNative() && account.kind === "signed-out") {
    return (
      <Suspense fallback={<Pending title={false} />}>
        <SignInStep failure={failure} unreachable={account.unreachable} />
      </Suspense>
    );
  }
  if (asking && account.kind === "signed-out") {
    return (
      <Suspense fallback={<Pending title={false} />}>
        <Consent
          origin={window.location.origin}
          onAccept={() => location.assign(`/auth/login?returnTo=${encodeURIComponent("/")}`)}
          onRefuse={() => {
            setAsking(false);
            // Back on the button that asked, once it is drawn again.
            requestAnimationFrame(() => signIn.current?.focus());
          }}
        />
      </Suspense>
    );
  }
  return (
    <section className="flex flex-col gap-4">
      <PageHeader
        title={
          account.kind === "unavailable"
            ? t("home.greeting", { name: account.user.displayName })
            : t("app.name")
        }
        trailing={
          // From 1 024 px the top bar carries the avatar to Réglages, one is enough; the apps have no top
          // bar.
          <div className="lg:hidden app:block">
            <AvatarLink
              name={account.kind === "unavailable" ? account.user.displayName : undefined}
            />
          </div>
        }
      />
      {failure && account.kind === "signed-out" && <p role="alert">{t(`signin.${failure}`)}</p>}
      {account.kind === "signed-out" && account.unreachable && (
        <p role="status">{t("home.serverDown")}</p>
      )}
      {account.kind === "unavailable" && <p role="status">{t("account.unavailable")}</p>}
      {account.kind === "signed-out" && (
        <Button ref={signIn} type="button" onClick={() => setAsking(true)}>
          {t("home.signIn")}
        </Button>
      )}
      <Link
        to="/tools"
        className="-ml-1 inline-flex min-h-11 items-center gap-0.5 self-start font-medium text-primary"
      >
        {t("home.toolsLink")}
        <ChevronRight aria-hidden className="size-5" />
      </Link>
    </section>
  );
}

// Home opens on the day's date and its session, then the gestures of the day and the trend;
// Body holds the rest.
function SignedInHome({ account }: { account: OpenAccount }) {
  const { t, i18n } = useTranslation();
  const today = useToday();
  const weighings = useWeighings(account).data;
  // Read once per visit to Accueil: Réglages changes it on another screen.
  const [trend] = useState(readHomeTrend);
  useCloseForgotten(account);
  // An account from before consent: the server refuses its sync until it agrees.
  if (useSyncStatus(account) === "consent") return <ConsentAgain account={account} />;
  return (
    <section className="flex flex-col gap-4">
      {/* The session's tint washed over the top of the page, behind the title; it scrolls away. */}
      <div aria-hidden="true" data-band className="home-band" />
      <PageHeader
        title={t("home.greeting", { name: account.user.displayName })}
        eyebrow={formatWeekday(today, i18n.language, today, { long: true })}
        trailing={
          <div className="lg:hidden app:block">
            <AvatarLink name={account.user.displayName} />
          </div>
        }
      />
      <SyncBanner account={account} />
      <TodaySession account={account} today={today} />
      {weighings && (
        <>
          <TodayCard account={account} weighings={weighings} today={today} />
          {trend === "shown" && <TrendCard account={account} weighings={weighings} today={today} />}
        </>
      )}
    </section>
  );
}

// The 7-day average as the card's figure, and the loss of the last complete week; nothing before
// the first weigh-in. The whole card opens Body, whose figure card shows the same figure.
function TrendCard({
  account,
  weighings,
  today,
}: {
  account: OpenAccount;
  weighings: Weighing[];
  today: ISODate;
}) {
  const { t } = useTranslation();
  const target = useTarget(account).data;
  // Read once per visit, as Home reads its trend.
  const [rangePill] = useState(readRangePill);
  if (weighings.length === 0) return null;
  const average = latestMovingAverage(weighings, today);
  const week = weeklySummaries(weighings, today).find((w) => w.status !== "in_progress");
  const lossPct = week?.lossPct ?? null;
  return (
    <section aria-labelledby="trend" className="flex flex-col gap-2">
      <h2 id="trend" className={sectionLabel}>
        {t("trend.title")}
      </h2>
      <Link to="/body" className={`${cardSurface} flex flex-col px-4 py-3.5`}>
        <span className="flex items-center justify-between text-muted-foreground">
          <DomainChip domain="body" icon={Scale}>
            {t("trend.average")}
          </DomainChip>
          <ChevronRight aria-hidden className="size-4" />
        </span>
        <TrendFigure
          averageKg={average?.averageKg ?? null}
          lossPct={lossPct}
          pill={
            rangePill === "shown" &&
            lossPct !== null &&
            target !== undefined &&
            inTargetRange(lossPct, target)
          }
          accent
        />
      </Link>
    </section>
  );
}

// The same notice for a signed-in account the server holds no consent for. « J'accepte » keeps it
// for this account, sent before the next sync; « Refuser » signs this device out, its entries kept
// here and the account kept on the server.
function ConsentAgain({ account }: { account: OpenAccount }) {
  const origin = consentOrigin();
  if (origin === null) return null;
  return (
    <Suspense fallback={<Pending title={false} />}>
      <Consent
        origin={origin}
        account={account.user.id}
        onAccept={() => account.engine.schedule()}
        onRefuse={() => void logout().catch(() => {})}
      />
    </Suspense>
  );
}

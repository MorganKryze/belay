import type { ISODate } from "@belay/shared/body/dates";
import { inTargetRange } from "@belay/shared/body/target";
import { latestMovingAverage, type Weighing, weeklySummaries } from "@belay/shared/body/weighings";
import { Link, lazyRouteComponent, useNavigate, useSearch } from "@tanstack/react-router";
import { ChevronRight, Scale } from "lucide-react";
import { Suspense, useEffect, useState } from "react";
import { useTranslation } from "react-i18next";
import { AvatarLink } from "@/components/avatar";
import { PageHeader } from "@/components/page-header";
import { SignInLink } from "@/components/sign-in-link";
import { consentOrigin, forgetConsent } from "@/lib/consent";
import { DomainChip } from "@/components/domain";
import { cardSurface, sectionLabel } from "@/components/surfaces";
import { SyncBanner } from "@/components/sync-banner";
import { TodayCard } from "@/components/today-card";
import { TodaySession } from "@/components/today-session";
import { TrendFigure } from "@/components/trend-figure";
import { formatWeekday } from "@/lib/format";
import { readHomeTrend, readRangePill } from "@/lib/home-trend";
import { readLocalId } from "@/lib/local-mode";
import { isNative, offersLocalMode, readInstance } from "@/lib/platform";
import { useToday } from "@/lib/today";
import {
  type OpenAccount,
  useAccount,
  useCloseForgotten,
  useTarget,
  useWeighings,
} from "@/sync/account";
import { Pending } from "./fallbacks";

// The iPhone app's first launch, before any instance is known; the browser never loads it.
const InstanceSetup = lazyRouteComponent(() => import("@/native/instance-setup"), "InstanceSetup");
// The Android app's first screen: local mode or a server.
const Welcome = lazyRouteComponent(() => import("@/native/welcome"), "Welcome");
// Its sign-in once the instance is known.
const SignInStep = lazyRouteComponent(() => import("@/native/sign-in-step"), "SignInStep");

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
      // A sign-in that failed or was cancelled at the provider keeps no tap: the next one asks.
      const origin = isSigninFailure(signin) ? consentOrigin() : null;
      if (origin !== null) forgetConsent(origin);
      void navigate({ to: "/", search: (prev) => ({ ...prev, signin: undefined }), replace: true });
    }
  }, [signin, navigate]);
  const account = useAccount();

  if (account.kind === "open") return <SignedInHome account={account} />;
  if (offersLocalMode() && readInstance() === null) {
    // A local account opening: the loader, never the first screen for a moment.
    if (readLocalId() !== null) return <Pending title={false} />;
    return (
      <Suspense fallback={<Pending title={false} />}>
        <Welcome />
      </Suspense>
    );
  }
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
        <SignInStep failure={failure} unreachable={account.unreachable} deleted={account.deleted} />
      </Suspense>
    );
  }
  return (
    <section className="flex flex-col gap-4">
      {account.kind === "signed-out" && account.deleted && (
        // A tinted card above the title, as the other notices that change what the screen holds.
        <p role="status" className="rounded-field bg-track p-3 text-(length:--text-secondary)">
          {t("account.deleted")}
        </p>
      )}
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
        // The browser is served by its instance: the sign-in starts at its notice.
        <SignInLink returnTo="/" />
      )}
      <Link
        to="/tools"
        className="inline-flex min-h-11 items-center gap-0.5 self-start font-medium text-primary"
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

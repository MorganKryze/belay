import { lazyRouteComponent, Outlet, useRouter, useRouterState } from "@tanstack/react-router";
import { FORGOTTEN_MS, liveSets, openWorkout } from "@belay/shared/training/rules";
import { Suspense, useEffect, useMemo, useState } from "react";
import { useTranslation } from "react-i18next";
import { ConsentBanner } from "@/components/consent-banner";
import { TabBar } from "@/components/tab-bar";
import { TopBar } from "@/components/top-bar";
import { UpdateBanner } from "@/components/update-banner";
import { holdLaunch } from "@/lib/launch";
import { useOnline } from "@/lib/online";
import { readLocalId } from "@/lib/local-mode";
import { isNative, offersLocalMode, readInstance } from "@/lib/platform";
import { usePresence } from "@/lib/presence";
import { type Account, AccountProvider, useAccount, useHistory } from "@/sync/account";

// The bar names exercises: it loads on demand, so the catalogue stays out of the shell.
const SessionBar = lazyRouteComponent(() => import("@/components/session-bar"), "SessionBar");
// The iPhone app's notification at the rest's end; the browser never loads it.
const NativeRestAlert = lazyRouteComponent(() => import("@/native/rest-alert"), "NativeRestAlert");

const TAB_ROOTS = ["/", "/workouts", "/body", "/tools"];

export function Layout() {
  return (
    <AccountProvider>
      <Shell />
    </AccountProvider>
  );
}

// The open session and its sets, for the bar above the tabs; null when nothing is open.
function useOpenSession(account: Account) {
  const history = useHistory(account.kind === "open" ? account : null).data;
  // The shell stays mounted across tabs and a refetch of the same data keeps `history` as it
  // was, so the verdict is also taken again when the session reaches the forgotten mark: past
  // it, the bar's ?start would begin a new session instead of reopening this one.
  const [tick, setTick] = useState(0);
  const open = useMemo(() => {
    if (account.kind !== "open" || !history) return null;
    const workout = openWorkout(history.workouts, { sets: history.sets, now: new Date() });
    if (!workout) return null;
    return { workout, sets: liveSets(history).filter((s) => s.workoutId === workout.id) };
    // `tick` only asks for a fresh verdict at the current time.
  }, [account.kind, history, tick]);
  useEffect(() => {
    if (!open) return;
    const last =
      open.sets
        .map((s) => s.doneAt)
        .sort()
        .at(-1) ?? open.workout.startedAt;
    const again = () => setTick((n) => n + 1);
    // A hidden tab holds timers back: coming back takes the verdict again too.
    const timer = setTimeout(again, Date.parse(last) + FORGOTTEN_MS + 1 - Date.now());
    document.addEventListener("visibilitychange", again);
    return () => {
      clearTimeout(timer);
      document.removeEventListener("visibilitychange", again);
    };
  }, [open]);
  return open;
}

function Shell() {
  const { t } = useTranslation();
  const online = useOnline();
  const account = useAccount();
  // Signed in, the sync banner of Home and Body speaks instead: offline with nothing waiting
  // needs no banner at all (§4.6).
  const offline = !online && account.kind !== "open";
  const banner = offline && !(isNative() && readInstance() === null);
  const router = useRouter();
  // The page on screen, not the one loading: the router announces a navigation before it starts
  // the page transition, and the chrome must still show the old page's dock and bars when the
  // transition takes its picture of it.
  const pathname = useRouterState({
    select: (s) => (s.resolvedLocation ?? s.location).pathname,
  });
  // The session and its summary are full screen covers, and Réglages with its pages is pushed
  // from the avatar, outside every tab: no dock on either (§4.2).
  // The notice shows alone, signed in or out: nothing to leave it by but its own two answers.
  // Android's first screen too: local mode or a server is chosen before anything else.
  const choosing =
    pathname === "/" && offersLocalMode() && readInstance() === null && readLocalId() === null;
  const docked = !choosing && !/^\/(?:workout|settings|consent)(?:\/|$)/.test(pathname);
  // The tab screens' frosted header pads itself below the notch; other screens keep the padding.
  // A banner sits above that header, so on a tab screen the padding comes back while one shows.
  const tabRoot = TAB_ROOTS.includes(pathname);
  const topBar = !choosing && !/^\/(?:workout|consent)(?:\/|$)/.test(pathname);
  const session = useOpenSession(account);
  // The launch screen of index.html sits outside the root and covers the wait for the account,
  // so the first screen shows the right one; the class fades it out once the account is known
  // and the page has drawn two frames. An answer that never comes (a hung request, storage that
  // never opens) must not keep it up: past the safety delay it goes anyway.
  const known = account.kind !== "loading";
  const [start] = useState(() => performance.now());
  useEffect(
    () => holdLaunch(known, () => document.body.classList.add("launched"), start),
    [known, start],
  );
  const bar = usePresence(docked ? session : null);
  // A client navigation lands focus on the new page's h1, so screen readers announce it. The
  // first load (no fromLocation) is left alone: the browser starts at the top already. A lazy
  // route mounts its h1 after the event, so wait for it.
  useEffect(() => {
    let watch: MutationObserver | undefined;
    const focusH1 = () => {
      const h1 = document.querySelector<HTMLElement>("main h1");
      if (!h1) return false;
      h1.setAttribute("tabindex", "-1");
      h1.focus({ preventScroll: true });
      return true;
    };
    const off = router.subscribe("onRendered", ({ fromLocation, pathChanged }) => {
      if (!fromLocation || !pathChanged) return;
      watch?.disconnect();
      if (focusH1()) return;
      watch = new MutationObserver(() => focusH1() && watch?.disconnect());
      watch.observe(document.body, { childList: true, subtree: true });
    });
    return () => {
      off();
      watch?.disconnect();
    };
  }, [router]);
  const name =
    account.kind === "open" || account.kind === "unavailable"
      ? account.user.displayName
      : undefined;
  return (
    <>
      {/* From 1 024 px in a browser the top bar stands in for the dock; an open session resumes from
        Accueil's Today card or Séances, so the session bar stays with the dock. The apps never show
        it (index.css). The session cover keeps the whole screen. */}
      {topBar && <TopBar name={name} />}
      {/* Under the top bar the column fills only the rest of the screen, so a short page does not
          scroll by the bar's height. */}
      <div
        className={`mx-auto flex min-h-dvh max-w-xl flex-col gap-6 ${
          // The program editor's content lays out in the top bar's 1 024 px box, the side padding
          // outside it; every other page keeps the column.
          pathname === "/workouts/program"
            ? "lg:max-w-[calc(64rem+max(1rem,env(safe-area-inset-left))+max(1rem,env(safe-area-inset-right)))]"
            : ""
        } ${topBar ? "lg:min-h-[calc(100dvh-var(--top-bar))]" : ""} ${
          tabRoot
            ? "has-[>[role=status]:not(.sr-only)]:pt-[max(1rem,env(safe-area-inset-top))]"
            : "pt-[max(1rem,env(safe-area-inset-top))]"
        } pr-[max(1rem,env(safe-area-inset-right))] pl-[max(1rem,env(safe-area-inset-left))] ${
          docked
            ? // The dock's height, its offset from the bottom edge and a gap above it, plus what
              // larger text adds to the dock (native/text-scale.ts); the toast sits on the same
              // line. Beside a rail (index.css), only the session bar holds the bottom.
              `${
                bar.shown
                  ? // The session bar, the gap to the tabs and the backing's top padding on top.
                    "[--chrome-bottom:calc(8.875rem+max(0.75rem,env(safe-area-inset-bottom))+var(--dock-extra,0px))] rail:[--chrome-bottom:calc(3.875rem+max(0.75rem,env(safe-area-inset-bottom)))]"
                  : "[--chrome-bottom:calc(4.5rem+max(0.75rem,env(safe-area-inset-bottom))+var(--dock-extra,0px))] rail:[--chrome-bottom:0.5rem]"
              } pb-[calc(var(--chrome-bottom)+0.5rem)] lg:[--chrome-bottom:0px]`
            : "pb-[max(1rem,env(safe-area-inset-bottom))]"
        }`}
      >
        {/* Mounted for good and filled when offline, so the change is announced. The app's first
            screen, before any instance, says it in its own field instead. */}
        <p
          role="status"
          className={banner ? "animate-drop-in rounded-chip bg-track p-3 text-sm" : "sr-only"}
        >
          {banner ? t("offline") : ""}
        </p>
        <UpdateBanner />
        <ConsentBanner />
        {isNative() && (
          <Suspense fallback={null}>
            <NativeRestAlert account={account} session={session} />
          </Suspense>
        )}
        {/* Grows to the tab bar, so a screen can pin a line to its bottom (Settings' version). */}
        <main className="flex flex-1 flex-col">
          <Outlet />
        </main>
        {docked && (
          // No box of its own, so the column's gap never counts it. A browser's top bar stands in
          // for it from 1 024 px; the apps keep it, as a rail, at every width.
          <div className="contents lg:hidden app:contents *:[view-transition-name:dock]">
            <TabBar
              above={
                bar.shown &&
                account.kind === "open" && (
                  <Suspense fallback={null}>
                    <SessionBar
                      account={account}
                      workout={bar.shown.workout}
                      sets={bar.shown.sets}
                      leaving={bar.leaving}
                      onAnimationEnd={bar.onAnimationEnd}
                    />
                  </Suspense>
                )
              }
            />
          </div>
        )}
      </div>
    </>
  );
}

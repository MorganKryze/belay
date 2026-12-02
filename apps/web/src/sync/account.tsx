import type { Change } from "@belay/shared/sync/schema";
import { rotationOf, SEED, type StoredPrograms } from "@belay/shared/training/stored-program";
import type { Slot } from "@belay/shared/training/workout";
import { useQuery, useQueryClient } from "@tanstack/react-query";
import {
  createContext,
  type ReactNode,
  useCallback,
  useContext,
  useEffect,
  useRef,
  useState,
  useSyncExternalStore,
} from "react";
import { deleteDB } from "idb";
import { fetchMe, postConsent } from "@/lib/api";
import { consentOrigin, forgetConsent, keepConsent, keptConsent } from "@/lib/consent";
import { MEDIA_CACHE } from "@/lib/media-flag";
import {
  accountDbName,
  type AccountDb,
  type ActiveSession,
  clearRejected,
  closeForgotten,
  openAccountDb,
  pendingCounts,
  readActivities,
  readAnnotations,
  readHistory,
  readIntake,
  readMeasures,
  readProfile,
  readPrograms,
  readRejected,
  readSessionView,
  readSteps,
  readSupplementLogs,
  readSupplements,
  readTarget,
  readWeights,
  recordChanges,
  recordSet,
  type SetInput,
  startWorkout,
} from "./db";
import type { VersionGap } from "@/lib/contract";
import { contractCheck, forgetInstance, nativeSession, offersLocalMode } from "@/lib/platform";
import { quietHealthRun } from "@/native/health-seal";
import { createSyncEngine, type SyncEngine } from "./engine";
import {
  clearErased,
  clearLastUser,
  type LastUser,
  markErased,
  readLastUser,
  readErased,
  wasErased,
  writeLastUser,
} from "./last-user";
import { LOCAL_ERASING_KEY, readAttach, readLocalId } from "@/lib/local-mode";

// erase: after the server's own 204 or 410 for this account's deletion, every tab drops its copy.
// local: the device's own account, on no instance; its engine never sends.
export type OpenAccount = {
  kind: "open";
  local?: true;
  // A local store whose attach is being sent: a resumed one, or one the person started.
  attaching?: true;
  // A local store whose resume at launch the instance's contract version held: who must update.
  attachHeld?: VersionGap;
  // A local store's attach run from a screen: `begin` marks it running (« Démarrer » waits) and
  // returns its end; `seal` closes the screens' connection before the attach's last read.
  attach?: { begin: () => () => void; seal: () => Promise<() => void> };
  user: LastUser;
  db: AccountDb;
  engine: SyncEngine;
  erase: () => Promise<void>;
};
export type Account =
  // finishing: an attach is erasing the local store, its records now the account's.
  | { kind: "loading"; finishing?: true }
  // deleted: the account was deleted on the server, and this device's copy erased.
  | { kind: "signed-out"; unreachable: boolean; deleted?: true }
  | OpenAccount
  // this browser refused to open the local database; local: it is this device's local store
  | { kind: "unavailable"; user: LastUser; local?: true };

// A local account has nothing to sync: its engine is always idle and never sends, so the screens
// that schedule or refresh a sync work as signed in.
const localEngine = (): SyncEngine => ({
  sync: async () => {},
  refresh: async () => {},
  schedule: () => {},
  start: () => () => {},
  status: () => "idle",
  subscribe: () => () => {},
  onLanded: () => () => {},
});

const AccountContext = createContext<Account>({ kind: "loading" });
export const useAccount = () => useContext(AccountContext);

type Opened =
  | {
      userId: string;
      db: AccountDb;
      engine: SyncEngine;
      erase: () => Promise<void>;
      local?: true;
    }
  | { userId: string };

// Every tab of this browser hears when one of them erases a deleted account.
const CHANNEL = "belay.account";
const channel = (): BroadcastChannel | null =>
  typeof BroadcastChannel === "undefined" ? null : new BroadcastChannel(CHANNEL);

// Sends the consent kept on this device for this account, if any. It belongs to the first
// account that sends it: kept for another one, it is dropped and the server's 403 asks again.
// Recorded, refused for an older notice or met by a deleted account, it is no longer kept.
// Unreached, it stays for the next sync's try.
async function recordKeptConsent(userId: string): Promise<void> {
  // The browser's one cookie: another account signed in from another tab never gets this tap.
  if (readLastUser()?.id !== userId) return;
  const origin = consentOrigin();
  const kept = origin === null ? null : keptConsent(origin);
  if (origin === null || kept === null) return;
  if (kept.account !== undefined && kept.account !== userId) return forgetConsent(origin);
  if (kept.account === undefined) keepConsent(origin, kept.version, kept.at, userId);
  if ((await postConsent(kept, userId)) !== "unreached") forgetConsent(origin);
}

// What an erased account leaves on the device besides its store: the tools' memory and the
// loops seen.
async function forgetDeviceLeftovers(): Promise<void> {
  try {
    // Loaded here: the tools' module brings Zod, kept out of the initial bundle.
    const { TOOL_STATE_KEY } = await import("@/lib/tool-storage");
    localStorage.removeItem(TOOL_STATE_KEY);
  } catch {
    // No storage: no tools' memory.
  }
  try {
    await caches.delete(MEDIA_CACHE);
  } catch {
    // No Cache Storage: no loops kept.
  }
}

export function AccountProvider({ children }: { children: ReactNode }) {
  const queryClient = useQueryClient();
  // Read once per launch: a local account asks no server who is signed in.
  // Read again after a resumed attach, which drops the local id once it is done.
  const [localId, setLocalId] = useState(readLocalId);
  // "always": offline, the request fails at once and the last account opens from the device.
  // Finishes a local erase a kill or a refused delete cut short, before any store opens and
  // before any server is asked who is signed in; a store never marked for erasing stays.
  const [swept, setSwept] = useState(false);
  // An attach a stop cut short, sent again while the local store's screens stay usable.
  const [attaching, setAttaching] = useState(false);
  const [attachHeld, setAttachHeld] = useState<VersionGap | null>(null);
  // Its last step: the local store's screens hold no connection until the erase.
  const [finishing, setFinishing] = useState(false);
  const resumed = useRef(false);
  useEffect(() => {
    // The erase code loads only on a launch with marks; none, nothing to sweep.
    const marked = (() => {
      try {
        return localStorage.getItem(LOCAL_ERASING_KEY) !== null;
      } catch {
        return false;
      }
    })();
    const sweep = marked
      ? import("./local-account").then((m) => m.sweepLocal())
      : Promise.resolve();
    sweep
      .catch((error: unknown) => {
        console.error("account: sweep failed:", error instanceof Error ? error.name : "unknown");
      })
      .finally(() => setSwept(true));
  }, []);
  // When the answer in hand was asked for: one sent before an erase proves nothing about it.
  const meSentAt = useRef(0);
  const me = useQuery({
    queryKey: ["me"],
    queryFn: () => {
      meSentAt.current = Date.now();
      return fetchMe();
    },
    networkMode: "always",
    enabled: localId === null && swept,
  });
  // The signed-in account; otherwise the last one on this device: offline, server unreachable,
  // or a session that expired (its entries wait on the device for the next sign-in).
  // The account this tab erased, or heard another tab erase: never opened again.
  const [erased, setErased] = useState<string | null>(null);
  useEffect(() => {
    if (!me.data) return;
    writeLastUser(me.data);
    // The server answers for the account: whatever erased it here (a backup since restored, say)
    // no longer holds. Runs on a new answer only, asked for after the erase, never on one kept
    // or computed from before it.
    const alive = me.data.id;
    if (!wasErased(alive)) return;
    clearErased(alive, meSentAt.current);
    if (!wasErased(alive)) setErased((was) => (was === alive ? null : was));
  }, [me.data]);
  const known = localId !== null ? { id: localId, displayName: "" } : (me.data ?? readLastUser());
  const user = known && known.id !== erased ? known : null;
  const userId = user?.id;
  const signedIn = useRef(false);
  signedIn.current = me.data?.id === userId;
  // The account this tab holds, for the erase messages: only one naming it closes this tab.
  const ownId = useRef<string | undefined>(undefined);
  ownId.current = known?.id;
  // The local store this tab holds, for an attach's erase message and the erased mark.
  const heldLocal = useRef(localId);
  heldLocal.current = localId;

  useEffect(() => {
    const heard = channel();
    if (!heard) return;
    heard.onmessage = (event: MessageEvent<unknown>) => {
      const data = event.data as { deleted?: unknown; attached?: unknown } | null;
      const deleted = data?.deleted;
      if (typeof deleted !== "string") return;
      // The local store an attach erased: its tab goes on to the account holding its data.
      if (data?.attached === true && deleted === heldLocal.current) setLocalId(null);
      // Another account's erase is not this tab's. Once its own is erased, it stays so: a later
      // message never replaces it, so the erased account never reopens.
      else if (deleted === ownId.current) setErased(deleted);
    };
    return () => heard.close();
  }, []);

  const [opened, setOpened] = useState<Opened | null>(null);
  // Bumped when the browser drops the connection: the effect below reopens it, and stops the
  // engine bound to the dead one.
  const [reopen, setReopen] = useState(0);
  // The local connection the screens hold now, whichever run opened it: a seal closes this one,
  // and while sealed no run hands a new one to the screens.
  const closeLive = useRef<() => void>(() => {});
  const sealed = useRef(false);
  // Before the attach's last read of the local rows: this connection goes as for an erase, so
  // the attach's own is the only one until the delete; given back when the attach needs another
  // pass or waits for a séance.
  const seal = useCallback(async () => {
    sealed.current = true;
    // A Health run on the local store finishes recording what Health answered before it closes.
    await quietHealthRun();
    closeLive.current();
    setOpened(null);
    setFinishing(true);
    return () => {
      sealed.current = false;
      setFinishing(false);
      setReopen((n) => n + 1);
    };
  }, []);
  const endAttach = useCallback(() => {
    sealed.current = false;
    setAttaching(false);
    setFinishing(false);
    setLocalId(readLocalId());
  }, []);
  const [attachControl] = useState(() => ({
    begin: () => {
      setAttaching(true);
      return endAttach;
    },
    seal,
  }));
  // A store erased under this tab: an attach's local one gives way to the account that holds
  // its data now (the local id is gone for good); any other reads erased. The erased state
  // follows the account this tab holds now, not one it erased before.
  const leave = useCallback((id: string) => {
    if (readErased()?.attached && id === heldLocal.current) setLocalId(null);
    else setErased(id);
  }, []);
  useEffect(() => {
    if (!userId || !swept) return;
    // Erased by another tab, its delete maybe not landed yet: opening it now would create it
    // again, empty, once the delete is done.
    if (wasErased(userId)) {
      leave(userId);
      return;
    }
    let cancelled = false;
    let close = () => {};
    openAccountDb(userId, {
      local: userId === localId,
      onLost: (lost) => {
        if (cancelled) return;
        setOpened(null);
        // Another tab is erasing it: its message closes this one for good, or its mark if the
        // message went out before this tab listened.
        if (lost?.deleted) {
          if (wasErased(userId)) leave(userId);
          return;
        }
        setReopen((n) => n + 1);
      },
    }).then(
      async (db) => {
        if (cancelled) return db.close();
        if (userId === localId) {
          if (sealed.current) return db.close();
          // What a landed sync does for an instance's store, done here at the launch and at
          // each return to the front, since no sync ever lands: forgotten sessions are closed.
          const settle = () =>
            closeForgotten(db, new Date()).then(
              async (closed) => {
                if (closed) await queryClient.invalidateQueries({ queryKey: ["local", userId] });
              },
              (error: unknown) => {
                console.error(
                  "account: local settle failed:",
                  error instanceof Error ? error.name : "unknown",
                );
              },
            );
          const onVisible = () => {
            if (document.visibilityState === "visible") void settle();
          };
          document.addEventListener("visibilitychange", onVisible);
          void settle();
          close = () => {
            document.removeEventListener("visibilitychange", onVisible);
            db.close();
          };
          closeLive.current = () => {
            cancelled = true;
            close();
          };
          // This tab's connection closes first, the other tabs' as the delete asks them to; the
          // store is never reopened, a failed delete included (its mark stays for the sweep).
          // Only once the delete has landed does this tab read erased and the others hear it.
          const eraseLocal = async () => {
            cancelled = true;
            close();
            await (await import("./local-account")).forgetLocal(userId);
            setErased(userId);
            const told = channel();
            told?.postMessage({ deleted: userId });
            told?.close();
          };
          setOpened({ userId, db, engine: localEngine(), erase: eraseLocal, local: true });
          // An attach the person confirmed and a stop cut short goes on once the store is open,
          // once per launch; its code loads only then. No mark, nothing is ever sent from here.
          // Decided at the first open only: a mark written later (a preview on screen) is never
          // taken for a stop by a reopen.
          const first = !resumed.current;
          resumed.current = true;
          if (first && readAttach()) {
            setAttaching(true);
            void import("./attach")
              .then((m) => m.resumeAttach(seal))
              .then((result) => setAttachHeld(result?.kind === "held" ? result.gap : null))
              .catch((error: unknown) => {
                console.error(
                  "account: attach failed:",
                  error instanceof Error ? error.name : "unknown",
                );
              })
              .finally(endAttach);
          }
          return;
        }
        const engine = createSyncEngine({
          userId,
          db,
          // The network part loads with the first sync: Zod stays out of the initial bundle.
          send: (request) => import("./transport").then((m) => m.postSync(request)),
          checkVersion: contractCheck(),
          // A consent whose first sending failed is sent again before the next sync; only once
          // the session is known to be this account's, never on the last one's offline reopen.
          beforeSend: async () => {
            if (signedIn.current) await recordKeptConsent(userId);
          },
          onApplied: () => void queryClient.invalidateQueries({ queryKey: ["local", userId] }),
          // Once a sync has landed, forgotten sessions are closed: judged on stale sets, a session would be wrongly removed.
          onSynced: async () => {
            if (!(await closeForgotten(db, new Date()))) return;
            await queryClient.invalidateQueries({ queryKey: ["local", userId] });
            engine.schedule();
          },
        });
        // Deleted elsewhere: every tab is told first, so none reopens what is erased here.
        const unsubscribe = engine.subscribe(() => {
          if (engine.status() !== "deleted" || cancelled) return;
          void erase();
        });
        async function erase() {
          markErased(userId!);
          const told = channel();
          told?.postMessage({ deleted: userId });
          told?.close();
          cancelled = true;
          close();
          setErased(userId!);
          // On Android the app then opens on its first screen, where local mode stays offered;
          // a browser is served by its own instance and keeps it.
          if (offersLocalMode()) forgetInstance();
          queryClient.setQueryData(["me"], null);
          try {
            await deleteDB(accountDbName(userId!));
          } catch (error) {
            console.error(
              "account: erase failed:",
              error instanceof Error ? error.name : "unknown",
            );
          }
          clearLastUser();
          // Everything else of the account on this device: the app's token, a consent
          // still kept for it, the tools' memory, the loops.
          const origin = consentOrigin();
          if (origin !== null && keptConsent(origin)?.account === userId) forgetConsent(origin);
          await forgetDeviceLeftovers();
          await nativeSession()
            ?.forget()
            .catch(() => {});
        }
        // Signed in with a consent kept from before the sign-in: recorded before the first sync.
        if (signedIn.current) await recordKeptConsent(userId);
        if (cancelled) return db.close();
        const stop = engine.start();
        close = () => {
          unsubscribe();
          stop();
          db.close();
        };
        setOpened({ userId, db, engine, erase });
      },
      () => {
        if (!cancelled) setOpened({ userId });
      },
    );
    return () => {
      cancelled = true;
      close();
    };
  }, [userId, localId, swept, queryClient, reopen, seal, endAttach, leave]);

  let account: Account;
  if (erased !== null && !user) account = { kind: "signed-out", unreachable: false, deleted: true };
  else if (!user)
    account =
      !swept || me.isPending
        ? { kind: "loading" }
        : { kind: "signed-out", unreachable: me.isError };
  else if (opened?.userId !== user.id)
    account = { kind: "loading", ...(finishing && { finishing: true }) };
  else if (!("db" in opened))
    account = { kind: "unavailable", user, ...(user.id === localId && { local: true }) };
  else
    account = {
      kind: "open",
      user,
      db: opened.db,
      engine: opened.engine,
      erase: opened.erase,
      ...(opened.local && { local: true }),
      ...(opened.local && attaching && { attaching: true }),
      ...(opened.local && attachHeld !== null && { attachHeld }),
      ...(opened.local && { attach: attachControl }),
    };
  return <AccountContext value={account}>{children}</AccountContext>;
}

// Local reads: "always", since IndexedDB needs no network (the default would pause them offline).
const local = (account: OpenAccount, what: string) => ["local", account.user.id, what] as const;

export const useWeighings = (account: OpenAccount) =>
  useQuery({
    queryKey: local(account, "weights"),
    queryFn: () => readWeights(account.db),
    networkMode: "always",
  });

export const useTarget = (account: OpenAccount) =>
  useQuery({
    queryKey: local(account, "target"),
    queryFn: () => readTarget(account.db),
    networkMode: "always",
  });

export const useMeasures = (account: OpenAccount) =>
  useQuery({
    queryKey: local(account, "measures"),
    queryFn: () => readMeasures(account.db),
    networkMode: "always",
  });

export const useIntake = (account: OpenAccount) =>
  useQuery({
    queryKey: local(account, "intake"),
    queryFn: () => readIntake(account.db),
    networkMode: "always",
  });

export const useProfile = (account: OpenAccount) =>
  useQuery({
    queryKey: local(account, "profile"),
    queryFn: () => readProfile(account.db),
    networkMode: "always",
  });

export const useSupplements = (account: OpenAccount) =>
  useQuery({
    queryKey: local(account, "supplements"),
    queryFn: () => readSupplements(account.db),
    networkMode: "always",
  });

export const useSupplementLogs = (account: OpenAccount) =>
  useQuery({
    queryKey: local(account, "supplementLogs"),
    queryFn: () => readSupplementLogs(account.db),
    networkMode: "always",
  });

export const useAnnotations = (account: OpenAccount) =>
  useQuery({
    queryKey: local(account, "annotations"),
    queryFn: () => readAnnotations(account.db),
    networkMode: "always",
  });

// The day's steps, and the activities still in place (session C's rule reads them too).
export const useSteps = (account: OpenAccount) =>
  useQuery({
    queryKey: local(account, "steps"),
    queryFn: () => readSteps(account.db),
    networkMode: "always",
  });

export const useActivities = (account: OpenAccount) =>
  useQuery({
    queryKey: local(account, "activities"),
    queryFn: () => readActivities(account.db),
    networkMode: "always",
  });

// A local account sends nothing, so nothing of its outbox ever waits to be sent.
export const readPending = (account: OpenAccount) =>
  account.local ? Promise.resolve({ weighings: 0, total: 0 }) : pendingCounts(account.db);

export const usePending = (account: OpenAccount) =>
  useQuery({
    queryKey: local(account, "pending"),
    queryFn: () => readPending(account),
    networkMode: "always",
  });

// Every session and set, for the shared rules (removed ones included: liveSets leaves them out).
// The shell asks in every account state: without an open account it waits, with no data.
export const useHistory = (account: OpenAccount | null) =>
  useQuery({
    queryKey: account ? local(account, "history") : ["local", null, "history"],
    queryFn: () => readHistory(account!.db),
    enabled: account !== null,
    networkMode: "always",
  });

// The programs and the active rotation, lettered; the starting program with no account.
const programRead = (programs: StoredPrograms) => ({ programs, rotation: rotationOf(programs) });
export const useProgram = (account: OpenAccount | null) =>
  useQuery({
    queryKey: account ? local(account, "program") : ["local", null, "program"],
    queryFn: async () => programRead(account ? await readPrograms(account.db) : SEED),
    networkMode: "always",
  });

// The open session with the history it is judged on, which change together (readSessionView).
export const useSessionView = (account: OpenAccount) =>
  useQuery({
    queryKey: local(account, "sessionView"),
    queryFn: () => readSessionView(account.db),
    networkMode: "always",
  });

// Forgotten sessions are closed again when Home opens: the app may have stayed open in the background since the start.
// A sync runs first (the one already going, when Home opens with the app); the engine closes
// forgotten sessions once it has landed.
export function useCloseForgotten({ engine }: OpenAccount) {
  useEffect(() => void engine.refresh(), [engine]);
}

export const useRejected = (account: OpenAccount) =>
  useQuery({
    queryKey: local(account, "rejected"),
    queryFn: () => readRejected(account.db),
    networkMode: "always",
  });

// The person has read the refused entries: the list and the banner go.
export function useClearRejected({ user, db }: OpenAccount) {
  const queryClient = useQueryClient();
  return useCallback(async () => {
    await clearRejected(db);
    await queryClient.invalidateQueries({ queryKey: ["local", user.id] });
  }, [db, queryClient, user.id]);
}

export const useSyncStatus = ({ engine }: OpenAccount) =>
  useSyncExternalStore(engine.subscribe, engine.status);

// Writes on the device first; the screen follows at once, the server when it can. Several
// changes are written together, or not at all; `active` (the open session) with them.
export function useRecord({ user, db, engine }: OpenAccount) {
  const queryClient = useQueryClient();
  return useCallback(
    async (
      change: Change | readonly Change[],
      options?: { active?: ActiveSession | null; written?: "some" },
    ) => {
      await recordChanges(db, "kind" in change ? [change] : change, options);
      await queryClient.invalidateQueries({ queryKey: ["local", user.id] });
      engine.schedule();
    },
    [db, engine, queryClient, user.id],
  );
}

// Starts a session of the program now, with the program session it comes from; the session
// open on this device, if any, wins.
export function useStartWorkout({ user, db, engine, attaching }: OpenAccount) {
  const queryClient = useQueryClient();
  return useCallback(
    async (id: string, sessionCode: string, plan: Slot[], sessionId?: string) => {
      // An attach is sending this phone's records: no séance starts until it ends.
      if (attaching) throw new Error("attaching");
      const startedAt = new Date().toISOString();
      const open = await startWorkout(db, {
        kind: "workout",
        id,
        field: "start",
        sessionCode,
        ...(sessionId && { sessionId }),
        plan,
        startedAt,
        at: startedAt,
      });
      await queryClient.invalidateQueries({ queryKey: ["local", user.id] });
      engine.schedule();
      return open;
    },
    [db, engine, queryClient, user.id, attaching],
  );
}

// ✓: the set, its queue entry and the open session in one transaction (recordSet).
export function useRecordSet({ user, db, engine }: OpenAccount) {
  const queryClient = useQueryClient();
  return useCallback(
    async (input: SetInput, active: ActiveSession) => {
      await recordSet(db, input, new Date().toISOString(), active);
      await queryClient.invalidateQueries({ queryKey: ["local", user.id] });
      engine.schedule();
    },
    [db, engine, queryClient, user.id],
  );
}

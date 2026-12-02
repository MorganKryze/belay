import type { Change } from "@belay/shared/sync/schema";
import { QueryClient, QueryClientProvider } from "@tanstack/react-query";
import { act, cleanup, render, screen, waitFor } from "@testing-library/react";
import { IDBFactory } from "fake-indexeddb";
import { openDB } from "idb";
import { createElement, useEffect } from "react";
import { afterEach, beforeEach, describe, expect, it, vi } from "vitest";
import { ExerciseLoop } from "@/components/exercise-loop";
import { readMedia, writeMedia } from "@/lib/media-flag";
import { apiFetch, readInstance, setNativeSession, writeInstance } from "@/lib/platform";
import { AccountProvider, type OpenAccount, useAccount, useRecord } from "./account";
import { sessionByCode, starterProgram } from "@belay/shared/training/program";
import { accountDbName, openAccountDb, readActiveSession, recordChanges, startWorkout } from "./db";
import { fakeApi } from "@/test/fake-api";
import { readErased, readLastUser, wasErased } from "./last-user";
import {
  forgetAttached,
  forgetLocal,
  localDbName,
  readLocalId,
  startLocal,
  sweepLocal,
} from "./local-account";

const ID = "0192c3d4-0000-7000-8000-00000000000a";
const OTHER = "0192c3d4-0000-7000-8000-00000000000b";
const weighing: Change = {
  kind: "weight",
  date: "2026-10-07",
  weightKg: 79.8,
  at: "2026-10-07T06:30:00.000Z",
};
const asApp = () => vi.stubGlobal("Capacitor", { isNativePlatform: () => true });
const names = async () => (await indexedDB.databases()).map((d) => d.name);

beforeEach(() => {
  indexedDB = new IDBFactory();
  localStorage.clear();
});
afterEach(() => {
  cleanup();
  vi.unstubAllGlobals();
  vi.restoreAllMocks();
});

describe("the local id", () => {
  it("is a UUID v7 kept on the device until forgotten", async () => {
    expect(readLocalId()).toBeNull();
    const id = await startLocal();
    expect(id).toMatch(/^[0-9a-f]{8}-[0-9a-f]{4}-7[0-9a-f]{3}-[89ab][0-9a-f]{3}-[0-9a-f]{12}$/);
    expect(readLocalId()).toBe(id);
    await forgetLocal(id);
    expect(readLocalId()).toBeNull();
  });

  it("names the store for the local id while local, in a browser and in the app", () => {
    expect(accountDbName(ID, true)).toBe(`belay.${ID}@local`);
    asApp();
    writeInstance("https://belay.example.org");
    expect(accountDbName(ID, true)).toBe(`belay.${ID}@local`);
  });
});

describe("the local store's name", () => {
  it("no instance's store can take the local name", () => {
    const local = localDbName(ID);
    const taken: string[] = [];
    // The local id kept on the device does not change an instance's name.
    localStorage.setItem("belay.localId", ID);
    taken.push(accountDbName(ID));
    asApp();
    for (const origin of ["https://belay.example.org", "http://localhost:8080", "https://local"]) {
      writeInstance(origin);
      taken.push(accountDbName(ID));
    }
    localStorage.removeItem("belay.instance");
    taken.push(accountDbName(ID));
    expect(taken).not.toContain(local);
  });
});

describe("erasing the local store", () => {
  it("marks it, drops the id, then removes it", async () => {
    const id = await startLocal();
    (await openAccountDb(id, { local: true })).close();
    let markedWhileRemoving: string | null = null;
    let idWhileRemoving: string | null = null;
    const real = indexedDB.deleteDatabase.bind(indexedDB);
    vi.spyOn(indexedDB, "deleteDatabase").mockImplementation((name) => {
      markedWhileRemoving = localStorage.getItem("belay.localErasing");
      idWhileRemoving = readLocalId();
      return real(name);
    });
    await forgetLocal(id);
    expect(markedWhileRemoving).toContain(id);
    // The mark keeps the id for the sweep; the id itself goes first, so it never opens again.
    expect(idWhileRemoving).toBeNull();
    expect(await names()).toEqual([]);
    expect(localStorage.getItem("belay.localErasing")).toBeNull();
  });

  it("a launch sweep removes only the marked local stores", async () => {
    await startLocal();
    const current = readLocalId()!;
    for (const id of [current, ID, OTHER]) (await openDB(localDbName(id), 1)).close();
    // OTHER's store was never marked: it stays, though its id is not the current one.
    localStorage.setItem("belay.localErasing", JSON.stringify([ID]));
    await sweepLocal();
    expect((await names()).sort()).toEqual([localDbName(current), localDbName(OTHER)].sort());
    expect(readLocalId()).toBe(current);
    expect(localStorage.getItem("belay.localErasing")).toBeNull();
  });
});

// A screen that records a weigh-in once the account opens, and says the account's state.
function Writer({ write }: { write: boolean }) {
  const account = useAccount();
  return account.kind === "open"
    ? createElement(Open, { account, write })
    : createElement("p", null, account.kind);
}
function Open({ account, write }: { account: OpenAccount; write: boolean }) {
  const record = useRecord(account);
  useEffect(() => {
    if (write) void record(weighing).then(() => document.body.append("written"));
  }, [record, write]);
  return createElement("p", null, `open${account.local ? ", local" : ""}`);
}
function launch(write = false) {
  const client = new QueryClient({ defaultOptions: { queries: { retry: false } } });
  return render(
    createElement(
      QueryClientProvider,
      { client },
      createElement(AccountProvider, null, createElement(Writer, { write })),
    ),
  );
}

describe("a local account", () => {
  it("opens as signed in, its engine idle, with no name and nothing kept as last user", async () => {
    await startLocal();
    vi.stubGlobal("fetch", vi.fn());
    launch();
    expect(await screen.findByText("open, local")).toBeTruthy();
    expect(readLastUser()).toBeNull();
  });

  it("a local write keeps the times a signed-in write gives", async () => {
    const signedIn = await openAccountDb(OTHER);
    await recordChanges(signedIn, [weighing]);
    const expected = await signedIn.getAll("weights");
    signedIn.close();

    const id = await startLocal();
    vi.stubGlobal("fetch", vi.fn());
    launch(true);
    await waitFor(() => expect(document.body.textContent).toContain("written"));
    cleanup();
    const local = await openAccountDb(id, { local: true });
    expect(await local.getAll("weights")).toEqual(expected);
    local.close();
  });

  it("nothing is fetched while local", async () => {
    asApp();
    writeInstance("https://belay.example.org");
    const token = vi.fn(() => "kept-token");
    setNativeSession({ token, forget: vi.fn(async () => {}) });
    await startLocal();
    const fetchSpy = vi.fn();
    vi.stubGlobal("fetch", fetchSpy);

    launch(true);
    await waitFor(() => expect(document.body.textContent).toContain("written"));
    // A reload: the same device opens the app again.
    cleanup();
    launch();
    expect(await screen.findByText("open, local")).toBeTruthy();
    // A return to the foreground.
    await act(async () => {
      Object.defineProperty(document, "visibilityState", { value: "visible", configurable: true });
      document.dispatchEvent(new Event("visibilitychange"));
      window.dispatchEvent(new Event("online"));
      await new Promise((r) => setTimeout(r, 50));
    });
    expect(fetchSpy).not.toHaveBeenCalled();
    // No token is read or kept for the local account.
    expect(token).not.toHaveBeenCalled();
  });
});

describe("a local account's export", () => {
  it("says it comes from this device's local account", async () => {
    const id = await startLocal();
    const db = await openAccountDb(id, { local: true });
    let blob: Blob | undefined;
    URL.createObjectURL = (b: Blob) => ((blob = b), "blob:export");
    URL.revokeObjectURL = () => {};
    vi.spyOn(HTMLAnchorElement.prototype, "click").mockImplementation(() => {});
    const { exportAccount } = await import("@/routes/settings/data-group");
    const account: OpenAccount = {
      kind: "open",
      local: true,
      user: { id, displayName: "" },
      db,
      engine: { status: () => "idle" } as OpenAccount["engine"],
      erase: async () => {},
    };
    await exportAccount(account, "fr");
    db.close();
    const file = JSON.parse(await blob!.text()) as { source: unknown };
    expect(file.source).toEqual({ kind: "local", id });
  });
});

describe("a marked local id", () => {
  it("is never given again: no start while it is marked, then a new id, and an unmarked one kept", async () => {
    localStorage.setItem("belay.localId", ID);
    localStorage.setItem("belay.localErasing", JSON.stringify([ID]));
    await expect(startLocal()).rejects.toThrow();
    expect(localStorage.getItem("belay.localId")).toBe(ID);
    await sweepLocal();
    const minted = await startLocal();
    expect(minted).not.toBe(ID);
    // An unmarked local id, say another tab's, is the device's local account: kept as it is.
    expect(await startLocal()).toBe(minted);
    expect(localStorage.getItem("belay.localId")).toBe(minted);
  });

  it("is never the current account, at this launch and the next", async () => {
    localStorage.setItem("belay.localId", ID);
    localStorage.setItem("belay.localErasing", JSON.stringify([ID]));
    const seeded = await openDB(localDbName(ID), 5, {
      upgrade: (db) => void db.createObjectStore("weights", { keyPath: "date" }),
    });
    await seeded.put("weights", { date: "2026-10-07", weightKg: 79.8, at: weighing.at });
    seeded.close();
    vi.stubGlobal(
      "fetch",
      vi.fn(async () => new Response(null, { status: 401 })),
    );
    for (let run = 0; run < 2; run++) {
      launch();
      expect(await screen.findByText("signed-out")).toBeTruthy();
      expect(screen.queryByText("open, local")).toBeNull();
      expect(await names()).not.toContain(localDbName(ID));
      cleanup();
    }
  });
});

describe("the local store's connection", () => {
  it("reopens the local store, whatever the device's kept id says by then", async () => {
    const id = await startLocal();
    vi.stubGlobal("fetch", vi.fn());
    launch();
    expect(await screen.findByText("open, local")).toBeTruthy();
    localStorage.removeItem("belay.localId");
    // Another tab upgrades the store: this connection is closed for it, and the account reopens.
    await new Promise<void>((done) => {
      const upgrade = indexedDB.open(localDbName(id), 6);
      upgrade.onsuccess = () => (upgrade.result.close(), done());
    });
    await act(() => new Promise((r) => setTimeout(r, 100)));
    expect(await names()).toEqual([localDbName(id)]);
  });
});

describe("starting local on a device that knew an instance", () => {
  it("forgets the session and the instance, and sends nothing for the loops", async () => {
    asApp();
    writeInstance("https://belay.example.org");
    writeMedia("on");
    const forget = vi.fn(async () => {});
    const token = vi.fn(() => "kept-token");
    setNativeSession({ token, forget });
    const fetchSpy = vi.fn();
    vi.stubGlobal("fetch", fetchSpy);
    await startLocal();
    expect(forget).toHaveBeenCalled();
    expect(readInstance()).toBeNull();
    expect(readMedia()).toBe("off");
    // A flag written back later, say by an old tab, still loads no loop while local.
    writeMedia("on");
    writeInstance("https://belay.example.org");
    render(createElement(ExerciseLoop, { exerciseId: "ds:0025", name: "Bench press" }));
    await act(() => new Promise((r) => setTimeout(r, 50)));
    await expect(apiFetch("/api/me")).rejects.toThrow();
    expect(fetchSpy).not.toHaveBeenCalled();
    expect(token).not.toHaveBeenCalled();
    // In a browser a loop is a video's own request: none is made while local either.
    cleanup();
    vi.stubGlobal("Capacitor", undefined);
    render(createElement(ExerciseLoop, { exerciseId: "ds:0026", name: "Bench press" }));
    expect(document.querySelector("video")).toBeNull();
  });
});

describe("settling while local", () => {
  const PLAN = [...sessionByCode("A", starterProgram)!.slots];
  const started = (id: string, ago: number): Change & { kind: "workout"; field: "start" } => {
    const at = new Date(Date.now() - ago).toISOString();
    return { kind: "workout", id, field: "start", sessionCode: "A", plan: PLAN, startedAt: at, at };
  };
  const settled = async (local: string, workout: string) => {
    const db = await openAccountDb(local, { local: true });
    const row = (await db.getAll("workouts")).find((w) => w.id === workout);
    const active = await readActiveSession(db);
    db.close();
    return active === null && (row?.endedAt != null || row?.removed === true);
  };

  it("closes a forgotten séance at launch and on a return to the front", async () => {
    const id = await startLocal();
    vi.stubGlobal("fetch", vi.fn());
    const before = await openAccountDb(id, { local: true });
    await startWorkout(before, started("0192c3d4-0000-7000-8000-0000000000c1", 8 * 3_600_000));
    before.close();
    launch();
    expect(await screen.findByText("open, local")).toBeTruthy();
    await waitFor(async () =>
      expect(await settled(id, "0192c3d4-0000-7000-8000-0000000000c1")).toBe(true),
    );

    const later = await openAccountDb(id, { local: true });
    await startWorkout(later, started("0192c3d4-0000-7000-8000-0000000000c2", 8 * 3_600_000));
    later.close();
    await act(async () => {
      Object.defineProperty(document, "visibilityState", { value: "visible", configurable: true });
      document.dispatchEvent(new Event("visibilitychange"));
    });
    await waitFor(async () =>
      expect(await settled(id, "0192c3d4-0000-7000-8000-0000000000c2")).toBe(true),
    );
  });
});

describe("a local erase", () => {
  it("tells the other tabs, which then read signed out", async () => {
    await startLocal();
    vi.stubGlobal("fetch", vi.fn());
    let erase: (() => Promise<void>) | null = null;
    function Tab() {
      const account = useAccount();
      if (account.kind === "open") erase ??= account.erase;
      return createElement("p", null, account.kind);
    }
    const tab = () =>
      render(
        createElement(
          QueryClientProvider,
          { client: new QueryClient() },
          createElement(AccountProvider, null, createElement(Tab)),
        ),
      );
    const first = tab();
    const second = tab();
    await waitFor(() => expect(second.container.textContent).toBe("open"));
    await waitFor(() => expect(first.container.textContent).toBe("open"));
    await act(() => erase!());
    await waitFor(() => expect(second.container.textContent).toBe("signed-out"));
  });
});

describe("two tabs in local mode", () => {
  it("share one local id, and an erase removes that id's store only", async () => {
    const mine = await startLocal();
    vi.stubGlobal("fetch", vi.fn());
    launch();
    expect(await screen.findByText("open, local")).toBeTruthy();
    // Tab B picks « Utilisation locale » meanwhile: it gets tab A's id.
    expect(await startLocal()).toBe(mine);
    (await openDB(localDbName(OTHER), 1)).close();
    // A later id kept by the time A erases: A's erase removes its own store and no other.
    localStorage.setItem("belay.localId", OTHER);
    await forgetLocal(mine);
    expect(await names()).toEqual([localDbName(OTHER)]);
    expect(readLocalId()).toBe(OTHER);
  });
});

describe("what a tab hears of another's erase", () => {
  const told = async (deleted: string) => {
    const channel = new BroadcastChannel("belay.account");
    channel.postMessage({ deleted });
    channel.close();
    await act(() => new Promise((r) => setTimeout(r, 100)));
  };
  let erase: (() => Promise<void>) | null = null;
  function Tab() {
    const account = useAccount();
    if (account.kind === "open") erase = account.erase;
    const deleted = account.kind === "signed-out" && account.deleted ? ", deleted" : "";
    return createElement("p", null, account.kind + deleted);
  }
  const tab = () =>
    render(
      createElement(
        QueryClientProvider,
        { client: new QueryClient({ defaultOptions: { queries: { retry: false } } }) },
        createElement(AccountProvider, null, createElement(Tab)),
      ),
    );

  it("a local tab that erased its account stays closed when another account is erased", async () => {
    const mine = await startLocal();
    vi.stubGlobal("fetch", vi.fn());
    const view = tab();
    await waitFor(() => expect(view.container.textContent).toBe("open"));
    await act(() => erase!());
    await told(OTHER);
    expect(view.container.textContent).toMatch(/^signed-out/);
    expect(await names()).not.toContain(localDbName(mine));
  });

  it("an instance's tab ignores a local account's erase", async () => {
    const api = fakeApi({ me: { id: ID, displayName: "Ada" } });
    vi.stubGlobal("fetch", api.fetchMock);
    const view = tab();
    await waitFor(() => expect(view.container.textContent).toBe("open"));
    const opened = erase;
    await told(OTHER);
    expect(view.container.textContent).toBe("open");
    expect(erase).toBe(opened);
    // Its own account's erase, heard after, still closes it.
    await told(ID);
    expect(view.container.textContent).toBe("signed-out, deleted");
  });
});

describe("the native token at a local start", () => {
  it("stays to forget until the forget lands", async () => {
    asApp();
    const forget = vi.fn(async (): Promise<void> => {
      throw new Error("keystore busy");
    });
    setNativeSession({ token: () => "kept-token", forget });
    await startLocal();
    expect(forget).toHaveBeenCalled();
    expect(localStorage.getItem("belay.tokenForget")).toBe("1");
    localStorage.clear();
    forget.mockResolvedValueOnce(undefined);
    await startLocal();
    expect(localStorage.getItem("belay.tokenForget")).toBeNull();
  });
});

describe("two tabs starting local at once", () => {
  it("get the same id, minted under the browser's lock", async () => {
    // Web Locks as a browser gives them: one holder per name at a time, across tabs.
    const queues = new Map<string, Promise<void>>();
    const request = vi.fn((name: string, body: () => Promise<unknown>) => {
      const run = (queues.get(name) ?? Promise.resolve()).then(body);
      queues.set(
        name,
        run.then(
          () => {},
          () => {},
        ),
      );
      return run;
    });
    vi.stubGlobal("navigator", { ...navigator, locks: { request } });
    const [a, b] = await Promise.all([startLocal(), startLocal()]);
    expect(a).toBe(b);
    expect(request).toHaveBeenCalledWith("belay.localId", expect.any(Function));
    expect(request).toHaveBeenCalledWith("belay.localErase", expect.any(Function));
  });
});

describe("an erase the browser refuses", () => {
  it("keeps the mark, never reopens the store, and the next launch's sweep finishes it", async () => {
    const id = await startLocal();
    (await openAccountDb(id, { local: true })).close();
    const spy = vi.spyOn(indexedDB, "deleteDatabase").mockImplementation(() => {
      throw new DOMException("refused", "UnknownError");
    });
    await expect(forgetLocal(id)).rejects.toThrow();
    expect(readLocalId()).toBeNull();
    expect(localStorage.getItem("belay.localErasing")).toContain(id);
    spy.mockRestore();
    await sweepLocal();
    expect(await names()).toEqual([]);
    expect(localStorage.getItem("belay.localErasing")).toBeNull();
  });
});

describe("a launch that finishes a cut erase", () => {
  it("clears the tools' memory and the loops too", async () => {
    localStorage.setItem("belay.localId", ID);
    localStorage.setItem("belay.localErasing", JSON.stringify([ID]));
    localStorage.setItem("belay.tools.v1", "{}");
    const deleted = vi.fn(async () => true);
    vi.stubGlobal("caches", { delete: deleted });
    vi.stubGlobal("fetch", vi.fn());
    launch();
    await waitFor(() => expect(localStorage.getItem("belay.localErasing")).toBeNull());
    expect(localStorage.getItem("belay.tools.v1")).toBeNull();
    expect(deleted).toHaveBeenCalledWith("belay-media");
  });

  it("runs under the browser's erase lock", async () => {
    const asked: string[] = [];
    vi.stubGlobal("navigator", {
      ...navigator,
      locks: {
        request: (name: string, fn: () => Promise<unknown>) => {
          asked.push(name);
          return fn();
        },
      },
    });
    await sweepLocal();
    expect(asked).toContain("belay.localErase");
  });
});

describe("a local erase and the instance", () => {
  it("forgets an instance, its token and its kept tap, so the relaunch shows the first screen", async () => {
    asApp();
    const forget = vi.fn(async () => {});
    setNativeSession({ token: vi.fn(() => null), forget });
    const id = await startLocal();
    forget.mockClear();
    writeInstance("https://belay.example.org");
    const { keepConsent } = await import("@/lib/consent");
    keepConsent("https://belay.example.org", 1, "2026-11-29T00:00:00.000Z");
    expect(localStorage.getItem("belay.consent")).toContain("belay.example.org");
    await forgetLocal(id);
    expect(readInstance()).toBeNull();
    expect(forget).toHaveBeenCalled();
    expect(localStorage.getItem("belay.tokenForget")).toBeNull();
    expect(localStorage.getItem("belay.consent") ?? "").not.toContain("belay.example.org");
  });
});

describe("a local erase's leftovers", () => {
  it("clears the tools' memory and the loops kept, and counts nothing waiting", async () => {
    await startLocal();
    vi.stubGlobal("fetch", vi.fn());
    localStorage.setItem("belay.tools.v1", "{}");
    const deleted = vi.fn(async () => true);
    vi.stubGlobal("caches", { delete: deleted });
    let account: OpenAccount | null = null;
    function Tab() {
      const a = useAccount();
      if (a.kind === "open") account ??= a;
      return createElement("p", null, a.kind);
    }
    render(
      createElement(
        QueryClientProvider,
        { client: new QueryClient() },
        createElement(AccountProvider, null, createElement(Tab)),
      ),
    );
    await waitFor(() => expect(account).not.toBeNull());
    await recordChanges(account!.db, [weighing]);
    const { pendingCounts } = await import("./db");
    expect((await pendingCounts(account!.db)).total).toBe(1);
    const { readPending } = await import("./account");
    expect(await readPending(account!)).toEqual({ weighings: 0, total: 0 });
    await act(() => account!.erase());
    expect(localStorage.getItem("belay.tools.v1")).toBeNull();
    expect(deleted).toHaveBeenCalledWith("belay-media");
    expect(await names()).toEqual([]);
  });
});

describe("a refused erase and the account started after it", () => {
  it("cleans up at the mark, so a later sweep leaves the current local account's tools, loops and id", async () => {
    const a = await startLocal();
    (await openAccountDb(a, { local: true })).close();
    localStorage.setItem("belay.tools.v1", "{}");
    const spy = vi.spyOn(indexedDB, "deleteDatabase").mockImplementation(() => {
      throw new DOMException("refused", "UnknownError");
    });
    await expect(forgetLocal(a)).rejects.toThrow();
    // The cleanup has run at the mark, before the refused delete.
    expect(localStorage.getItem("belay.tools.v1")).toBeNull();
    // A refused delete leaves the sweep finished for this launch, the mark kept.
    await sweepLocal();
    expect(localStorage.getItem("belay.localErasing")).toContain(a);
    spy.mockRestore();
    // A local account current by then, its tools' memory written.
    localStorage.setItem("belay.localId", OTHER);
    localStorage.setItem("belay.tools.v1", '{"b":1}');
    const deleted = vi.fn(async () => true);
    vi.stubGlobal("caches", { delete: deleted });
    await sweepLocal();
    expect(await names()).not.toContain(localDbName(a));
    expect(localStorage.getItem("belay.localErasing")).toBeNull();
    expect(localStorage.getItem("belay.tools.v1")).toBe('{"b":1}');
    expect(deleted).not.toHaveBeenCalled();
    expect(readLocalId()).toBe(OTHER);
  });

  it("starts no local account while an earlier erase is still marked", async () => {
    localStorage.setItem("belay.localErasing", JSON.stringify([ID]));
    await expect(startLocal()).rejects.toThrow();
    expect(localStorage.getItem("belay.localId")).toBeNull();
  });
});

describe("a refused erase after a sign-in from local mode", () => {
  it("leaves no instance, token or consent, and the relaunch asks no server who is signed in", async () => {
    asApp();
    const forget = vi.fn(async () => {});
    setNativeSession({ token: vi.fn(() => "t1"), forget });
    const id = await startLocal();
    writeInstance("https://belay.example.org");
    const { keepConsent } = await import("@/lib/consent");
    keepConsent("https://belay.example.org", 1, "2026-11-29T00:00:00.000Z");
    const spy = vi.spyOn(indexedDB, "deleteDatabase").mockImplementation(() => {
      throw new DOMException("refused", "UnknownError");
    });
    await expect(forgetLocal(id)).rejects.toThrow();
    expect(readInstance()).toBeNull();
    expect(forget).toHaveBeenCalled();
    expect(localStorage.getItem("belay.consent") ?? "").not.toContain("belay.example.org");
    spy.mockRestore();
  });

  it("asks no server who is signed in before the launch's sweep has cleaned up", async () => {
    asApp();
    setNativeSession({ token: vi.fn(() => "t1"), forget: vi.fn(async () => {}) });
    // Cut right after the mark: the instance is still kept.
    localStorage.setItem("belay.localErasing", JSON.stringify([ID]));
    writeInstance("https://belay.example.org");
    // The loops' cache takes its time: the sweep's cleanup is not done before the first render.
    vi.stubGlobal("caches", {
      delete: () => new Promise((resolve) => setTimeout(() => resolve(true), 50)),
    });
    const fetchMock = vi.fn(async () => Response.json({ id: "u1", displayName: "Alex" }));
    vi.stubGlobal("fetch", fetchMock);
    launch();
    expect(await screen.findByText("signed-out")).toBeTruthy();
    expect(readInstance()).toBeNull();
    expect(fetchMock).not.toHaveBeenCalled();
  });
});

const refuseDeletes = () =>
  vi.spyOn(indexedDB, "deleteDatabase").mockImplementation(() => {
    throw new DOMException("refused", "UnknownError");
  });
const cleanedMark = (id: string) =>
  localStorage.setItem("belay.localErasing", JSON.stringify([{ id, cleaned: true }]));

describe("a mark whose cleanup has run", () => {
  it("is written cleaned before the delete is tried", async () => {
    const id = await startLocal();
    let markAtDelete: string | null = null;
    vi.spyOn(indexedDB, "deleteDatabase").mockImplementation(() => {
      markAtDelete = localStorage.getItem("belay.localErasing");
      throw new DOMException("refused", "UnknownError");
    });
    await expect(forgetLocal(id)).rejects.toThrow();
    expect(JSON.parse(markAtDelete!)).toEqual([{ id, cleaned: true }]);
  });

  it("never cleans again: an instance signed in meanwhile keeps its sign-in across launches", async () => {
    asApp();
    const forget = vi.fn(async () => {});
    setNativeSession({ token: vi.fn(() => "t1"), forget });
    cleanedMark(ID);
    refuseDeletes();
    writeInstance("https://belay.example.org");
    localStorage.setItem("belay.lastUser", JSON.stringify({ id: "u1", displayName: "Alex" }));
    const { keepConsent } = await import("@/lib/consent");
    keepConsent("https://belay.example.org", 1, "2026-11-29T00:00:00.000Z");
    localStorage.setItem("belay.tools.v1", "{}");
    const deleted = vi.fn(async () => true);
    vi.stubGlobal("caches", { delete: deleted });
    // The sweep alone keeps the consent; a signed-in launch then sends it, and drops it once sent.
    await sweepLocal();
    expect(localStorage.getItem("belay.consent")).toContain("belay.example.org");
    const fetchMock = vi.fn(async () => Response.json({ id: "u1", displayName: "Alex" }));
    vi.stubGlobal("fetch", fetchMock);
    for (let run = 0; run < 3; run++) {
      launch();
      await waitFor(() => expect(fetchMock).toHaveBeenCalled());
      expect(readInstance()).toBe("https://belay.example.org");
      expect(readLastUser()?.id).toBe("u1");
      expect(localStorage.getItem("belay.tools.v1")).toBe("{}");
      expect(localStorage.getItem("belay.tokenForget")).toBeNull();
      expect(forget).not.toHaveBeenCalled();
      expect(deleted).not.toHaveBeenCalled();
      expect(localStorage.getItem("belay.localErasing")).toContain(ID);
      cleanup();
      fetchMock.mockClear();
    }
  });

  it("is read from the old list of ids as not cleaned, and cleaned once by the sweep", async () => {
    localStorage.setItem("belay.localErasing", JSON.stringify([ID]));
    localStorage.setItem("belay.tools.v1", "{}");
    refuseDeletes();
    await sweepLocal();
    expect(localStorage.getItem("belay.tools.v1")).toBeNull();
    expect(JSON.parse(localStorage.getItem("belay.localErasing")!)).toEqual([
      { id: ID, cleaned: true },
    ]);
    localStorage.setItem("belay.tools.v1", "{}");
    await sweepLocal();
    expect(localStorage.getItem("belay.tools.v1")).toBe("{}");
  });

  it("never locks local mode: a delete always refused still lets a new local account start", async () => {
    cleanedMark(ID);
    refuseDeletes();
    await sweepLocal();
    const id = await startLocal();
    expect(id).not.toBe(ID);
    expect(localDbName(id)).not.toBe(localDbName(ID));
    expect(readLocalId()).toBe(id);
  });
});

describe("a sweep that cannot finish", () => {
  it("lets the launch go on when the delete stays blocked", async () => {
    const held = await openDB(localDbName(ID), 1);
    held.addEventListener("versionchange", () => {}); // never closes
    cleanedMark(ID);
    vi.stubGlobal(
      "fetch",
      vi.fn(async () => new Response(null, { status: 401 })),
    );
    launch();
    expect(await screen.findByText("signed-out", {}, { timeout: 7000 })).toBeTruthy();
    expect(localStorage.getItem("belay.localErasing")).toContain(ID);
    held.close();
  }, 10_000);

  // Another id than the test above: its delete, still pending, lands later and drops its own mark.
  it("lets the launch go on when the delete never answers", async () => {
    cleanedMark(OTHER);
    await neverAnsweredDeletes();
    vi.stubGlobal(
      "fetch",
      vi.fn(async () => new Response(null, { status: 401 })),
    );
    launch();
    expect(await screen.findByText("signed-out", {}, { timeout: 7000 })).toBeTruthy();
    expect(localStorage.getItem("belay.localErasing")).toContain(OTHER);
  }, 10_000);
});

// Every delete answers with a real request that never settles: an open held back by a
// connection that never closes, so neither its success nor its error ever fires.
async function neverAnsweredDeletes() {
  const held = await openDB("held", 1);
  held.addEventListener("versionchange", () => {}); // never closes
  vi.spyOn(indexedDB, "deleteDatabase").mockImplementation(() => indexedDB.open("held", 2));
}

describe("an erase whose delete never answers", () => {
  it("ends within the timeout, the mark kept for the next launch", async () => {
    const id = await startLocal();
    await neverAnsweredDeletes();
    const started = Date.now();
    await expect(forgetLocal(id)).rejects.toThrow("timed out");
    expect(Date.now() - started).toBeLessThan(7000);
    expect(JSON.parse(localStorage.getItem("belay.localErasing")!)).toEqual([
      { id, cleaned: true },
    ]);
    expect(readLocalId()).toBeNull();
  }, 10_000);
});

describe("a sweep whose loops' cache never answers", () => {
  it("has forgotten the instance and the last user before it times out", async () => {
    localStorage.setItem("belay.localErasing", JSON.stringify([ID, OTHER]));
    writeInstance("https://belay.example.org");
    localStorage.setItem("belay.lastUser", JSON.stringify({ id: "u1", displayName: "Alex" }));
    const deleted = vi.fn(() => new Promise<boolean>(() => {}));
    vi.stubGlobal("caches", { delete: deleted });
    await expect(sweepLocal()).rejects.toThrow();
    expect(readInstance()).toBeNull();
    expect(readLastUser()).toBeNull();
    // One cleanup for all the marks a kill left uncleaned.
    expect(deleted).toHaveBeenCalledTimes(1);
  }, 10_000);
});

describe("the erase the other tabs read", () => {
  it("names the local account once its erase is past the point of no return", async () => {
    const id = await startLocal();
    await forgetLocal(id);
    expect(wasErased(id)).toBe(true);
  });

  it("names no account when the erase stops before its mark", async () => {
    const id = await startLocal();
    const spy = vi.spyOn(Storage.prototype, "setItem").mockImplementation((key) => {
      if (key === "belay.localErasing") throw new DOMException("full", "QuotaExceededError");
    });
    await expect(forgetLocal(id)).rejects.toThrow();
    spy.mockRestore();
    expect(wasErased(id)).toBe(false);
  });

  it("names the local account an attach erased, as attached", async () => {
    const id = await startLocal();
    await forgetAttached(id);
    expect(readErased()).toMatchObject({ id, attached: true });
  });
});

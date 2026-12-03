import { QueryClient, QueryClientProvider } from "@tanstack/react-query";
import { cleanup, render, screen, waitFor } from "@testing-library/react";
import { IDBFactory } from "fake-indexeddb";
import { deleteDB } from "idb";
import type { ReactNode } from "react";
import { afterEach, beforeEach, describe, expect, it, vi } from "vitest";
import { seedId, SEED_PROGRAM_ID } from "@belay/shared/training/stored-program";
import { logout } from "@/lib/api";
import { answer } from "@/test/answer";
import { fakeApi } from "@/test/fake-api";
import { type OpenAccount, AccountProvider, useAccount, useProgram, useWeighings } from "./account";
import * as dbModule from "./db";
import { openAccountDb, readWeights, recordChange } from "./db";
import { keepConsent, keptConsent } from "@/lib/consent";
import { setNativeSession } from "@/lib/platform";
import { markErased, readLastUser, wasErased, writeLastUser } from "./last-user";

vi.mock("./db", async (original) => {
  const actual = await original<typeof import("./db")>();
  return { ...actual, openAccountDb: vi.fn(actual.openAccountDb) };
});

// Lets a test drive the launch's resume with the seal the provider hands it.
const attachHook = vi.hoisted(() => ({
  resume: undefined as
    | undefined
    | ((seal: () => Promise<() => void>) => Promise<import("./attach").AttachResult | null>),
}));
vi.mock("./attach", async (original) => {
  const actual = await original<typeof import("./attach")>();
  return {
    ...actual,
    resumeAttach: (seal: () => Promise<() => void>) =>
      attachHook.resume ? attachHook.resume(seal) : actual.resumeAttach(seal),
  };
});

const sleep = (ms: number) => new Promise((r) => setTimeout(r, ms));
// The session answer arrives late, so the last account on the device opens (and syncs) first.
function slowMe(api: ReturnType<typeof fakeApi>) {
  const real = api.fetchMock.getMockImplementation()!;
  api.fetchMock.mockImplementation(async (input, init) => {
    if (String(input) === "/api/me") await sleep(150);
    return real(input, init);
  });
}

const ADA = { id: "user-ada", displayName: "Ada" };
const BOB = { id: "user-bob", displayName: "Bob" };

function Weighings({ account }: { account: OpenAccount }) {
  const { data } = useWeighings(account);
  return <p>{data ? `${account.user.displayName}: ${data.length} weigh-ins` : "reading"}</p>;
}

function Probe() {
  const account = useAccount();
  if (account.kind === "open") return <Weighings account={account} />;
  if (account.kind === "signed-out")
    return <p>{`signed out${account.unreachable ? ", unreachable" : ""}`}</p>;
  return <p>{account.kind}</p>;
}

function mount() {
  const client = new QueryClient({ defaultOptions: { queries: { retry: false } } });
  render(
    <QueryClientProvider client={client}>
      <AccountProvider>
        <Probe />
      </AccountProvider>
    </QueryClientProvider>,
  );
}

beforeEach(() => {
  indexedDB = new IDBFactory();
});
afterEach(() => {
  attachHook.resume = undefined;
  cleanup();
  localStorage.clear();
  vi.unstubAllGlobals();
});

async function weighIn(userId: string) {
  const db = await openAccountDb(userId);
  await recordChange(db, {
    kind: "weight",
    date: "2026-10-07",
    weightKg: 79.8,
    at: "2026-10-07T06:30:00.000Z",
  });
  db.close();
}

describe("the current account", () => {
  it("opens the signed-in account and remembers it on the device", async () => {
    fakeApi({ me: ADA });
    mount();
    expect(await screen.findByText("Ada: 0 weigh-ins")).toBeTruthy();
    expect(readLastUser()).toEqual(ADA);
  });

  it("opens the last account from the device when offline", async () => {
    await weighIn(ADA.id);
    writeLastUser(ADA);
    fakeApi({ me: "down" });
    mount();
    expect(await screen.findByText("Ada: 1 weigh-ins")).toBeTruthy();
  });

  it("keeps the last account open when its session expired, so its entries wait", async () => {
    await weighIn(ADA.id);
    writeLastUser(ADA);
    fakeApi({ me: null });
    mount();
    expect(await screen.findByText("Ada: 1 weigh-ins")).toBeTruthy();
  });

  it("is signed out with no account on the device", async () => {
    fakeApi({ me: null });
    mount();
    expect(await screen.findByText("signed out")).toBeTruthy();
  });

  it("says the server is unreachable when there is no account to open", async () => {
    fakeApi({ me: "down" });
    mount();
    expect(await screen.findByText("signed out, unreachable")).toBeTruthy();
  });

  it("switches to the account that signed in, and never sends the other one's entries", async () => {
    await weighIn(ADA.id);
    writeLastUser(ADA);
    const api = fakeApi({ me: BOB });
    slowMe(api);
    mount();
    // Ada's account opens first and tries her queue under Bob's session: refused with a 409.
    await waitFor(() => expect(api.requests.map((r) => r.account)).toContain(ADA.id));
    expect(api.requests[0]!.account).toBe(ADA.id);
    expect(api.requests[0]!.changes).toHaveLength(1);
    expect(await screen.findByText("Bob: 0 weigh-ins")).toBeTruthy();
    expect(readLastUser()).toEqual(BOB);
    await waitFor(() => expect(api.requests.some((r) => r.account === BOB.id)).toBe(true));
    expect(
      api.requests.filter((r) => r.account === BOB.id).every((r) => r.changes.length === 0),
    ).toBe(true);
    expect([...api.rows.values()]).toEqual([]); // Ada's change was never accepted
    expect(await readWeights(await openAccountDb(ADA.id))).toHaveLength(1);
  });

  it("stops the previous account's engine when the account switches", async () => {
    await weighIn(ADA.id);
    writeLastUser(ADA);
    const api = fakeApi({ me: BOB });
    slowMe(api);
    mount();
    expect(await screen.findByText("Bob: 0 weigh-ins")).toBeTruthy();
    await sleep(30);
    api.requests.length = 0;
    window.dispatchEvent(new Event("online"));
    document.dispatchEvent(new Event("visibilitychange"));
    await waitFor(() => expect(api.requests.length).toBeGreaterThan(0));
    await sleep(30);
    expect(api.requests.map((r) => r.account)).not.toContain(ADA.id);
  });

  it("stops the engine when the provider unmounts", async () => {
    const api = fakeApi({ me: ADA });
    mount();
    expect(await screen.findByText("Ada: 0 weigh-ins")).toBeTruthy();
    await waitFor(() => expect(api.requests.length).toBeGreaterThan(0));
    cleanup();
    const sent = api.requests.length;
    window.dispatchEvent(new Event("online"));
    document.dispatchEvent(new Event("visibilitychange"));
    await sleep(50);
    expect(api.requests).toHaveLength(sent);
  });

  it("reopens the database when the connection is lost, and writes and syncs again", async () => {
    const api = fakeApi({ me: ADA });
    let account: OpenAccount | undefined;
    function Capture() {
      const a = useAccount();
      if (a.kind === "open") account = a;
      return null;
    }
    const client = new QueryClient({ defaultOptions: { queries: { retry: false } } });
    render(
      <QueryClientProvider client={client}>
        <AccountProvider>
          <Capture />
        </AccountProvider>
      </QueryClientProvider>,
    );
    await waitFor(() => expect(account).toBeDefined());
    const first = account!;
    const open = vi.mocked(dbModule.openAccountDb);
    const calls = open.mock.calls.length;
    first.db.close(); // the browser dropped it
    open.mock.calls[calls - 1]![1]!.onLost!();
    await waitFor(() => expect(open.mock.calls.length).toBe(calls + 1));
    await waitFor(() => expect(account!.db).not.toBe(first.db));
    const change = {
      kind: "weight" as const,
      date: "2026-10-07",
      weightKg: 79.8,
      at: "2026-10-07T06:30:00.000Z",
    };
    await recordChange(account!.db, change);
    await account!.engine.sync();
    expect(account!.engine.status()).toBe("idle");
    expect(api.requests.at(-1)!.changes).toEqual([change]);
    expect(api.rows.get("2026-10-07")?.weightKg).toBe(79.8);
  });

  it("says so when the browser refuses the local database", async () => {
    writeLastUser(ADA);
    fakeApi({ me: ADA });
    vi.spyOn(indexedDB, "open").mockImplementation(() => {
      throw new DOMException("The user denied permission", "SecurityError");
    });
    mount();
    expect(await screen.findByText("unavailable")).toBeTruthy();
  });
});

describe("the account's consent", () => {
  // Tapped just before the sign-in: an unclaimed tap lasts 10 minutes.
  const AT = new Date().toISOString();
  const urls = (api: ReturnType<typeof fakeApi>) =>
    api.fetchMock.mock.calls.map(([input]) => String(input));

  it("posts the kept consent before the first sync and syncs once it is recorded", async () => {
    keepConsent(window.location.origin, 1, AT);
    let recorded = false;
    const api = fakeApi({
      me: ADA,
      consent: async (body) => {
        expect(body).toEqual({ version: 1, at: AT, account: ADA.id });
        recorded = true;
        return new Response(null, { status: 204 });
      },
      sync: (request) =>
        recorded
          ? Response.json(api.server(request))
          : Response.json({ error: "consent_required" }, { status: 403 }),
    });
    mount();
    expect(await screen.findByText("Ada: 0 weigh-ins")).toBeTruthy();
    await waitFor(() => expect(api.requests.length).toBeGreaterThan(0));
    const seen = urls(api);
    expect(seen.indexOf("/api/consent")).toBeGreaterThan(-1);
    expect(seen.indexOf("/api/consent")).toBeLessThan(seen.indexOf("/api/sync"));
    expect(keptConsent(window.location.origin)).toBeNull(); // recorded: nothing left to send
  });

  it("posts the kept consent again before the next sync when the first post failed", async () => {
    keepConsent(window.location.origin, 1, AT);
    let posts = 0;
    let account: OpenAccount | undefined;
    function Capture() {
      const a = useAccount();
      if (a.kind === "open") account = a;
      return null;
    }
    const api = fakeApi({
      me: ADA,
      consent: async () =>
        ++posts === 1 ? new Response(null, { status: 502 }) : new Response(null, { status: 204 }),
      sync: (request) =>
        posts >= 2
          ? Response.json(api.server(request))
          : Response.json({ error: "consent_required" }, { status: 403 }),
    });
    render(
      <QueryClientProvider client={new QueryClient()}>
        <AccountProvider>
          <Capture />
        </AccountProvider>
      </QueryClientProvider>,
    );
    await waitFor(() => expect(account).toBeDefined());
    await account!.engine.sync();
    expect(account!.engine.status()).toBe("idle");
    expect(posts).toBe(2);
    expect(keptConsent(window.location.origin)).toBeNull();
  });

  it("gives a kept consent to one account only: the next one to sign in is asked again", async () => {
    keepConsent(window.location.origin, 1, AT);
    let posts = 0;
    const consented = new Set<string>();
    let me: typeof ADA = ADA;
    const api = fakeApi({ me: ADA });
    const real = api.fetchMock.getMockImplementation()!;
    api.fetchMock.mockImplementation(async (input, init) => {
      const url = String(input);
      if (url === "/api/me") return Response.json(me);
      if (url === "/api/consent") {
        posts++;
        consented.add(me.id);
        return new Response(null, { status: 204 });
      }
      if (url === "/api/sync" && !consented.has(me.id)) {
        api.requests.push(JSON.parse(String(init?.body)));
        return Response.json({ error: "consent_required" }, { status: 403 });
      }
      if (url === "/api/sync") {
        const request = JSON.parse(String(init?.body));
        api.requests.push(request);
        return Response.json(api.server({ ...request, changes: [] }));
      }
      return real(input, init);
    });
    let account: OpenAccount | undefined;
    function Capture() {
      const a = useAccount();
      if (a.kind === "open") account = a;
      return <p>{a.kind === "open" ? a.user.displayName : a.kind}</p>;
    }
    const tree = () => (
      <QueryClientProvider client={new QueryClient()}>
        <AccountProvider>
          <Capture />
        </AccountProvider>
      </QueryClientProvider>
    );
    render(tree());
    expect(await screen.findByText("Ada")).toBeTruthy();
    await waitFor(() => expect(account?.engine.status()).toBe("idle"));
    expect(posts).toBe(1);
    // Ada signs out; Bob signs in on the same instance in this browser.
    cleanup();
    localStorage.removeItem("belay.lastUser");
    me = BOB;
    account = undefined;
    render(tree());
    expect(await screen.findByText("Bob")).toBeTruthy();
    await waitFor(() => expect(account?.engine.status()).toBe("consent"));
    expect(posts).toBe(1);
  });

  it("drops a kept consent another account already claimed, so the server asks again", async () => {
    keepConsent(window.location.origin, 1, AT, ADA.id);
    let posts = 0;
    let account: OpenAccount | undefined;
    function Capture() {
      const a = useAccount();
      if (a.kind === "open") account = a;
      return null;
    }
    fakeApi({
      me: BOB,
      consent: async () => {
        posts++;
        return new Response(null, { status: 204 });
      },
      sync: () => Response.json({ error: "consent_required" }, { status: 403 }),
    });
    render(
      <QueryClientProvider client={new QueryClient()}>
        <AccountProvider>
          <Capture />
        </AccountProvider>
      </QueryClientProvider>,
    );
    await waitFor(() => expect(account?.engine.status()).toBe("consent"));
    expect(posts).toBe(0);
    expect(keptConsent(window.location.origin)).toBeNull();
  });

  it("drops the kept consent when its account turns out deleted (410)", async () => {
    keepConsent(window.location.origin, 1, AT);
    fakeApi({
      me: ADA,
      consent: async () => Response.json({ error: "account_deleted" }, { status: 410 }),
      sync: () => Response.json({ error: "account_deleted" }, { status: 410 }),
    });
    mount();
    expect(await screen.findByText("signed out")).toBeTruthy();
    expect(keptConsent(window.location.origin)).toBeNull();
  });

  it("shows consent on a 403 and sends nothing", async () => {
    await weighIn(ADA.id);
    writeLastUser(ADA);
    let account: OpenAccount | undefined;
    function Capture() {
      const a = useAccount();
      if (a.kind === "open") account = a;
      return null;
    }
    const api = fakeApi({
      me: ADA,
      sync: () => Response.json({ error: "consent_required" }, { status: 403 }),
    });
    render(
      <QueryClientProvider client={new QueryClient()}>
        <AccountProvider>
          <Capture />
        </AccountProvider>
      </QueryClientProvider>,
    );
    await waitFor(() => expect(account?.engine.status()).toBe("consent"));
    expect([...api.rows.values()]).toEqual([]);
    // Held, not dropped nor refused: the entry waits in the queue for the consent.
    expect(await dbModule.readOutbox(account!.db, 10)).toHaveLength(1);
    expect(await dbModule.readRejected(account!.db)).toEqual([]);
  });
});

describe("an account deleted elsewhere", () => {
  it("erases the account's database in every tab on 410, none reopened", async () => {
    await weighIn(ADA.id);
    writeLastUser(ADA);
    let gone = false;
    const api = fakeApi({
      me: ADA,
      sync: (request) =>
        gone
          ? Response.json({ error: "account_deleted" }, { status: 410 })
          : Response.json(api.server(request)),
    });
    const tabs: (OpenAccount | undefined)[] = [undefined, undefined];
    function Tab({ n }: { n: 0 | 1 }) {
      const a = useAccount();
      if (a.kind === "open") tabs[n] = a;
      return <p>{`tab ${n}: ${a.kind}`}</p>;
    }
    for (const n of [0, 1] as const)
      render(
        <QueryClientProvider
          client={new QueryClient({ defaultOptions: { queries: { retry: false } } })}
        >
          <AccountProvider>
            <Tab n={n} />
          </AccountProvider>
        </QueryClientProvider>,
      );
    expect(await screen.findByText("tab 0: open")).toBeTruthy();
    expect(await screen.findByText("tab 1: open")).toBeTruthy();
    await tabs[0]!.engine.sync();
    await tabs[1]!.engine.sync();
    const open = vi.mocked(dbModule.openAccountDb);
    const opened = open.mock.calls.length;
    gone = true;
    await tabs[0]!.engine.sync();
    expect(await screen.findByText("tab 0: signed-out")).toBeTruthy();
    expect(await screen.findByText("tab 1: signed-out")).toBeTruthy();
    await waitFor(async () => expect(await indexedDB.databases()).toEqual([]));
    await sleep(50);
    expect(open.mock.calls.length).toBe(opened);
    expect(await indexedDB.databases()).toEqual([]);
    expect(readLastUser()).toBeNull();
  });
  it("lands a tab that missed the erase message on the deleted line, its store never reopened", async () => {
    // No channel: the message went out before this tab listened, as for a page just loaded.
    vi.stubGlobal("BroadcastChannel", undefined);
    await weighIn(ADA.id);
    writeLastUser(ADA);
    let gone = false;
    const api = fakeApi({
      me: ADA,
      sync: (request) =>
        gone
          ? Response.json({ error: "account_deleted" }, { status: 410 })
          : Response.json(api.server(request)),
    });
    const tabs: (OpenAccount | undefined)[] = [undefined, undefined];
    function Tab({ n }: { n: 0 | 1 }) {
      const a = useAccount();
      if (a.kind === "open") tabs[n] = a;
      const line = a.kind === "signed-out" && a.deleted ? ", deleted" : "";
      return <p>{`tab ${n}: ${a.kind}${line}`}</p>;
    }
    for (const n of [0, 1] as const)
      render(
        <QueryClientProvider
          client={new QueryClient({ defaultOptions: { queries: { retry: false } } })}
        >
          <AccountProvider>
            <Tab n={n} />
          </AccountProvider>
        </QueryClientProvider>,
      );
    expect(await screen.findByText("tab 0: open")).toBeTruthy();
    expect(await screen.findByText("tab 1: open")).toBeTruthy();
    await tabs[0]!.engine.sync();
    const open = vi.mocked(dbModule.openAccountDb);
    const opened = open.mock.calls.length;
    gone = true;
    await tabs[0]!.engine.sync();
    expect(await screen.findByText("tab 0: signed-out, deleted")).toBeTruthy();
    expect(await screen.findByText("tab 1: signed-out, deleted")).toBeTruthy();
    await waitFor(async () => expect(await indexedDB.databases()).toEqual([]));
    await sleep(50);
    expect(open.mock.calls.length).toBe(opened);
    expect(await indexedDB.databases()).toEqual([]);
  });

  it("keeps waiting, never reopening, when its store is deleted with no erase behind it", async () => {
    await weighIn(ADA.id);
    writeLastUser(ADA);
    fakeApi({ me: ADA });
    mount();
    expect(await screen.findByText("Ada: 1 weigh-ins")).toBeTruthy();
    const open = vi.mocked(dbModule.openAccountDb);
    const opened = open.mock.calls.length;
    await deleteDB(`belay.${ADA.id}`);
    expect(await screen.findByText("loading")).toBeTruthy();
    await sleep(50);
    expect(open.mock.calls.length).toBe(opened);
    expect(screen.queryByText(/signed out/)).toBeNull();
  });
});

describe("an account erased in another tab", () => {
  it("never opens a store an erase has marked, even before its delete lands", async () => {
    await weighIn(ADA.id);
    writeLastUser(ADA);
    markErased(ADA.id);
    fakeApi({ me: null });
    const open = vi.mocked(dbModule.openAccountDb);
    const opened = open.mock.calls.length;
    function Tab() {
      const a = useAccount();
      return <p>{`${a.kind}${a.kind === "signed-out" && a.deleted ? ", deleted" : ""}`}</p>;
    }
    render(
      <QueryClientProvider
        client={new QueryClient({ defaultOptions: { queries: { retry: false } } })}
      >
        <AccountProvider>
          <Tab />
        </AccountProvider>
      </QueryClientProvider>,
    );
    expect(await screen.findByText("signed-out, deleted")).toBeTruthy();
    await sleep(50);
    expect(open.mock.calls.length).toBe(opened);
  });

  it("forgets the erase once the server says the account is alive, and opens it", async () => {
    await weighIn(ADA.id);
    writeLastUser(ADA);
    markErased(ADA.id);
    fakeApi({ me: ADA });
    mount();
    expect(await screen.findByText("Ada: 1 weigh-ins")).toBeTruthy();
    expect(wasErased(ADA.id)).toBe(false);
  });
});

describe("an erase and the server's answers", () => {
  function Tab() {
    const a = useAccount();
    return <p>{`${a.kind}${a.kind === "signed-out" && a.deleted ? ", deleted" : ""}`}</p>;
  }
  function render2() {
    const client = new QueryClient({ defaultOptions: { queries: { retry: false } } });
    render(
      <QueryClientProvider client={client}>
        <AccountProvider>
          <Tab />
        </AccountProvider>
      </QueryClientProvider>,
    );
    return client;
  }

  it("keeps the erase when the answer was sent before it", async () => {
    await weighIn(ADA.id);
    writeLastUser(ADA);
    // Written after the request below goes out: the answer was computed before the delete.
    localStorage.setItem("belay.erased", JSON.stringify({ id: ADA.id, at: Date.now() + 60_000 }));
    fakeApi({ me: ADA });
    render2();
    expect(await screen.findByText("signed-out, deleted")).toBeTruthy();
    await sleep(50);
    expect(wasErased(ADA.id)).toBe(true);
    expect(screen.queryByText("open")).toBeNull();
  });

  it("reads erased, not loading, when the account it holds next is the one erased", async () => {
    await weighIn(ADA.id);
    await weighIn(BOB.id);
    writeLastUser(ADA);
    markErased(ADA.id);
    const api = fakeApi({ me: null });
    const client = render2();
    expect(await screen.findByText("signed-out, deleted")).toBeTruthy();
    await waitFor(() => expect(api.fetchMock).toHaveBeenCalled());
    await sleep(20);
    markErased(BOB.id);
    client.setQueryData(["me"], BOB);
    await sleep(50);
    expect(screen.getByText("signed-out, deleted")).toBeTruthy();
  });
});

describe("one cookie for every tab", () => {
  // Tapped just before the sign-in: an unclaimed tap lasts 10 minutes.
  const AT = new Date().toISOString();

  it("keeps the database when a 410 comes while the browser's account is another one", async () => {
    await weighIn(ADA.id);
    writeLastUser(ADA);
    fakeApi({ me: "down" });
    let account: OpenAccount | undefined;
    function Capture() {
      const a = useAccount();
      if (a.kind === "open") account = a;
      return null;
    }
    render(
      <QueryClientProvider
        client={new QueryClient({ defaultOptions: { queries: { retry: false } } })}
      >
        <AccountProvider>
          <Capture />
        </AccountProvider>
      </QueryClientProvider>,
    );
    await waitFor(() => expect(account).toBeDefined());
    // Bob signed in in another tab: the cookie is his, and his account was deleted.
    writeLastUser(BOB);
    fakeApi({ me: BOB, sync: () => Response.json({ error: "account_deleted" }, { status: 410 }) });
    await account!.engine.sync();
    expect(account!.engine.status()).toBe("expired");
    await sleep(30);
    expect((await indexedDB.databases()).map((d) => d.name)).toContain(
      dbModule.accountDbName(ADA.id),
    );
  });

  it("never posts a consent once the browser's account is another one", async () => {
    keepConsent(window.location.origin, 1, AT);
    let posts = 0;
    let account: OpenAccount | undefined;
    function Capture() {
      const a = useAccount();
      if (a.kind === "open") account = a;
      return null;
    }
    fakeApi({
      me: ADA,
      consent: async () => {
        posts++;
        return new Response(null, { status: 502 });
      },
      sync: () => Response.json({ error: "consent_required" }, { status: 403 }),
    });
    render(
      <QueryClientProvider client={new QueryClient()}>
        <AccountProvider>
          <Capture />
        </AccountProvider>
      </QueryClientProvider>,
    );
    await waitFor(() => expect(account?.engine.status()).toBe("consent"));
    const before = posts;
    expect(before).toBeGreaterThan(0);
    expect(keptConsent(window.location.origin)?.account).toBe(ADA.id);
    writeLastUser(BOB);
    await account!.engine.sync();
    expect(posts).toBe(before);
  });

  it("erases the bearer token, the kept consent and the tools' memory with the account", async () => {
    await weighIn(ADA.id);
    writeLastUser(ADA);
    keepConsent(window.location.origin, 1, AT, ADA.id);
    localStorage.setItem("belay.tools.v1", JSON.stringify({ plates: [20] }));
    const forget = vi.fn(async () => {});
    setNativeSession({ token: () => null, forget });
    fakeApi({
      me: ADA,
      consent: async () => new Response(null, { status: 502 }),
      sync: () => Response.json({ error: "account_deleted" }, { status: 410 }),
    });
    mount();
    expect(await screen.findByText("signed out")).toBeTruthy();
    await waitFor(() => expect(readLastUser()).toBeNull());
    expect(forget).toHaveBeenCalled();
    expect(keptConsent(window.location.origin)).toBeNull();
    expect(localStorage.getItem("belay.tools.v1")).toBeNull();
  });

  for (const where of ["android", "browser"] as const) {
    it(`${where === "android" ? "forgets" : "keeps"} the instance's address with a deleted account in the ${where}`, async () => {
      if (where === "android")
        vi.stubGlobal("Capacitor", { isNativePlatform: () => true, getPlatform: () => "android" });
      // An empty address keeps the stand-in's same-origin paths.
      localStorage.setItem("belay.instance", "");
      setNativeSession({ token: () => "t1", forget: async () => {} });
      fakeApi({
        me: ADA,
        sync: () => Response.json({ error: "account_deleted" }, { status: 410 }),
      });
      mount();
      expect(await screen.findByText("signed out")).toBeTruthy();
      await waitFor(() => expect(readLastUser()).toBeNull());
      expect(localStorage.getItem("belay.instance")).toBe(where === "android" ? null : "");
      vi.unstubAllGlobals();
    });
  }
});

describe("the program", () => {
  function Rotation({ account }: { account: OpenAccount | null }) {
    const { data } = useProgram(account);
    return (
      <p>{data ? `rotation ${data.rotation.map((t) => t.name ?? t.code).join(",")}` : "reading"}</p>
    );
  }
  function OpenRotation() {
    const account = useAccount();
    return account.kind === "open" ? <Rotation account={account} /> : <p>{account.kind}</p>;
  }
  const renderWith = (node: ReactNode) =>
    render(
      <QueryClientProvider
        client={new QueryClient({ defaultOptions: { queries: { retry: false } } })}
      >
        <AccountProvider>{node}</AccountProvider>
      </QueryClientProvider>,
    );

  it("gives the starting program's rotation with no account", async () => {
    fakeApi({ me: null });
    renderWith(<Rotation account={null} />);
    expect(await screen.findByText("rotation A,B,C")).toBeTruthy();
  });

  it("gives the stored rotation once a sync brings it", async () => {
    // The account renamed session A on another device.
    const renamed = {
      id: seedId(1),
      name: "Poussée",
      nameAt: "2026-10-07T06:30:00.000Z",
      programId: SEED_PROGRAM_ID,
      position: 0,
      placeAt: null,
      removed: false,
      removedAt: null,
    };
    fakeApi({ me: ADA, sync: () => Response.json(answer({ programSessions: [renamed] })) });
    renderWith(<OpenRotation />);
    expect(await screen.findByText("rotation Poussée,B,C")).toBeTruthy();
  });
});

describe("signing out", () => {
  it("forgets the account on the device but keeps its data", async () => {
    await weighIn(ADA.id);
    writeLastUser(ADA);
    fakeApi({ me: ADA });
    const assign = vi.fn();
    vi.stubGlobal("location", { assign });
    await logout();
    expect(assign).toHaveBeenCalledWith("https://idp.example/logout");
    expect(readLastUser()).toBeNull();
    expect(await readWeights(await openAccountDb(ADA.id))).toHaveLength(1);
  });

  it("keeps the account when the server could not sign out", async () => {
    writeLastUser(ADA);
    fakeApi({ me: ADA, logout: async () => new Response("Bad Gateway", { status: 502 }) });
    await expect(logout()).rejects.toThrow();
    await waitFor(() => expect(readLastUser()).toEqual(ADA));
  });
});

describe("attaching the local records at launch", () => {
  async function localWeighIn(id: string) {
    const db = await openAccountDb(id, { local: true });
    await recordChange(db, {
      kind: "weight",
      date: "2026-10-07",
      weightKg: 79.8,
      at: "2026-10-07T06:30:00.000Z",
    });
    db.close();
  }

  it("never sends a local record on its own, with an instance and a session kept but no attach started", async () => {
    await localWeighIn("local-1");
    localStorage.setItem("belay.localId", "local-1");
    localStorage.setItem("belay.instance", "https://belay.example");
    writeLastUser(ADA);
    const api = fakeApi({ me: ADA });
    mount();
    expect(await screen.findByText(": 1 weigh-ins")).toBeTruthy();
    await sleep(50);
    expect(api.requests).toEqual([]);
    expect(api.fetchMock).not.toHaveBeenCalled();
  });

  it("goes on to the account when an attach in another tab deletes the local store", async () => {
    await localWeighIn("local-1");
    await weighIn(ADA.id);
    localStorage.setItem("belay.localId", "local-1");
    fakeApi({ me: ADA });
    mount();
    expect(await screen.findByText(": 1 weigh-ins")).toBeTruthy();
    const open = vi.mocked(dbModule.openAccountDb);
    const opened = open.mock.calls.length;
    // The other tab's attach, past its point of no return: the account holds the records.
    writeLastUser(ADA);
    await (await import("./local-account")).forgetAttached("local-1");
    expect(await screen.findByText("Ada: 1 weigh-ins")).toBeTruthy();
    expect(open.mock.calls.slice(opened).some(([id]) => id === "local-1")).toBe(false);
  });

  it("goes on to the account offline when the other tab's attach names it only after the delete", async () => {
    await localWeighIn("local-1");
    await weighIn(ADA.id);
    localStorage.setItem("belay.localId", "local-1");
    fakeApi({ me: "down" });
    mount();
    expect(await screen.findByText(": 1 weigh-ins")).toBeTruthy();
    const open = vi.mocked(dbModule.openAccountDb);
    const opened = open.mock.calls.length;
    // The attach's own order: the local store goes first, the last account is written after.
    await (await import("./local-account")).forgetAttached("local-1");
    writeLastUser(ADA);
    expect(await screen.findByText("Ada: 1 weigh-ins")).toBeTruthy();
    expect(open.mock.calls.slice(opened).some(([id]) => id === "local-1")).toBe(false);
  });

  it("never reopens the local store an attach has erased, even before its delete lands", async () => {
    await localWeighIn("local-1");
    await weighIn(ADA.id);
    markErased("local-1", true);
    localStorage.setItem("belay.localId", "local-1");
    writeLastUser(ADA);
    fakeApi({ me: ADA });
    const open = vi.mocked(dbModule.openAccountDb);
    const opened = open.mock.calls.length;
    mount();
    expect(await screen.findByText("Ada: 1 weigh-ins")).toBeTruthy();
    expect(open.mock.calls.slice(opened).some(([id]) => id === "local-1")).toBe(false);
  });

  it("resumes an attach a stop cut short after the local screen, then opens the account", async () => {
    await localWeighIn("local-1");
    localStorage.setItem("belay.localId", "local-1");
    localStorage.setItem("belay.instance", "https://belay.example");
    setNativeSession({ token: () => "t1", forget: async () => {} });
    localStorage.setItem(
      "belay.attach",
      JSON.stringify({
        account: ADA.id,
        origin: "https://belay.example",
        batchSize: 500,
        state: "offline",
        consent: { version: 1, at: "2026-10-07T06:00:00.000Z" },
      }),
    );
    writeLastUser(ADA);
    const api = fakeApi({ me: ADA });
    mount();
    expect(await screen.findByText(": 1 weigh-ins")).toBeTruthy();
    expect(await screen.findByText("Ada: 1 weigh-ins")).toBeTruthy();
    expect(api.requests.flatMap((r) => r.changes)).toHaveLength(1);
    expect(localStorage.getItem("belay.localId")).toBeNull();
    expect(localStorage.getItem("belay.attach")).toBeNull();
  });

  // Each render that shows the sealed finish tries a write on the last store the screens held.
  type Sealed = { db: dbModule.AccountDb; error: string };
  function sealProbe() {
    const state = { kept: undefined as dbModule.AccountDb | undefined, sealed: [] as Sealed[] };
    function SealProbe() {
      const account = useAccount();
      if (account.kind === "open" && account.local) state.kept = account.db;
      if (account.kind === "loading" && account.finishing && state.kept) {
        let error = "none";
        try {
          state.kept.transaction("weights", "readwrite");
        } catch (e) {
          error = String((e as { name?: unknown }).name);
        }
        state.sealed.push({ db: state.kept, error });
      }
      return <Probe />;
    }
    const client = new QueryClient({ defaultOptions: { queries: { retry: false } } });
    render(
      <QueryClientProvider client={client}>
        <AccountProvider>
          <SealProbe />
        </AccountProvider>
      </QueryClientProvider>,
    );
    return state;
  }
  function keptResume() {
    localStorage.setItem("belay.localId", "local-1");
    localStorage.setItem("belay.instance", "https://belay.example");
    setNativeSession({ token: () => "t1", forget: async () => {} });
    localStorage.setItem(
      "belay.attach",
      JSON.stringify({
        account: ADA.id,
        origin: "https://belay.example",
        batchSize: 500,
        state: "offline",
        consent: { version: 1, at: "2026-10-07T06:00:00.000Z" },
      }),
    );
    writeLastUser(ADA);
  }

  it("tells the local screens a resume the instance's version held", async () => {
    await localWeighIn("local-1");
    keptResume();
    fakeApi({ me: ADA });
    attachHook.resume = async () => ({ kind: "held", gap: "instance-behind" });
    function HeldProbe() {
      const account = useAccount();
      return <p>{account.kind === "open" ? `held: ${account.attachHeld ?? "none"}` : "…"}</p>;
    }
    const client = new QueryClient({ defaultOptions: { queries: { retry: false } } });
    render(
      <QueryClientProvider client={client}>
        <AccountProvider>
          <HeldProbe />
        </AccountProvider>
      </QueryClientProvider>,
    );
    expect(await screen.findByText("held: instance-behind")).toBeTruthy();
  });

  it("closes the screens' local store while the resumed attach finishes", async () => {
    await localWeighIn("local-1");
    keptResume();
    fakeApi({ me: ADA });
    const state = sealProbe();
    expect(await screen.findByText("Ada: 1 weigh-ins")).toBeTruthy();
    expect(state.sealed.length).toBeGreaterThan(0);
    expect(state.sealed.every((s) => s.error === "InvalidStateError")).toBe(true);
  });

  it("a reopen of the local store never cancels a preview begun after the launch", async () => {
    await localWeighIn("local-1");
    localStorage.setItem("belay.localId", "local-1");
    localStorage.setItem("belay.instance", "https://belay.example");
    writeLastUser(ADA);
    fakeApi({ me: ADA });
    const state = sealProbe();
    expect(await screen.findByText(": 1 weigh-ins")).toBeTruthy();
    const preview = { account: ADA.id, origin: "https://belay.example", batchSize: 500 };
    localStorage.setItem(
      "belay.attach",
      JSON.stringify({ ...preview, state: "preview", pulled: true }),
    );
    const open = vi.mocked(dbModule.openAccountDb);
    const calls = open.mock.calls.length;
    const first = state.kept!;
    first.close();
    open.mock.calls[calls - 1]![1]!.onLost!();
    await waitFor(() => expect(state.kept).not.toBe(first));
    await sleep(50);
    expect(localStorage.getItem("belay.attach")).not.toBeNull();
  });

  it("a store a run opens while the finish is sealed again never reaches the screens", async () => {
    await localWeighIn("local-1");
    keptResume();
    fakeApi({ me: ADA });
    const seen = { open: false, error: "none" };
    let sealedAgain = false;
    const box: { state?: ReturnType<typeof sealProbe> } = {};
    attachHook.resume = async (seal) => {
      await waitFor(() => expect(box.state?.kept).toBeDefined());
      (await seal())();
      const unseal = await seal();
      sealedAgain = true;
      await sleep(100);
      try {
        box.state!.kept!.transaction("weights", "readwrite");
      } catch (e) {
        seen.error = String((e as { name?: unknown }).name);
      }
      sealedAgain = false;
      unseal();
      return null;
    };
    box.state = sealProbe();
    const watch = setInterval(() => {
      if (sealedAgain && screen.queryByText(/weigh-ins/)) seen.open = true;
    }, 5);
    await waitFor(() => expect(seen.error).not.toBe("none"), { timeout: 2000 });
    clearInterval(watch);
    expect(seen.error).toBe("InvalidStateError");
    expect(seen.open).toBe(false);
  });

  it("closes the store reopened after a pass, in the next pass's finish too", async () => {
    await localWeighIn("local-1");
    keptResume();
    const api = fakeApi({ me: ADA });
    const real = api.fetchMock.getMockImplementation()!;
    let wrote = false;
    const state = sealProbe();
    api.fetchMock.mockImplementation(async (input, init) => {
      const body = String(input) === "/api/sync" ? JSON.parse(String(init?.body)) : null;
      if (!wrote && body?.changes?.length > 0 && state.kept) {
        wrote = true;
        await recordChange(state.kept, {
          kind: "weight",
          date: "2026-10-08",
          weightKg: 79.4,
          at: "2026-10-08T06:30:00.000Z",
        });
      }
      return real(input, init);
    });
    expect(await screen.findByText("Ada: 2 weigh-ins")).toBeTruthy();
    expect(wrote).toBe(true);
    const first = state.sealed[0]!.db;
    const later = state.sealed.filter((s) => s.db !== first);
    expect(later.length).toBeGreaterThan(0);
    expect(state.sealed.every((s) => s.error === "InvalidStateError")).toBe(true);
  });
});

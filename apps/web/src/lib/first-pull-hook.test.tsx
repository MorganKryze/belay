import { QueryClient, QueryClientProvider, useQuery } from "@tanstack/react-query";
import { act, cleanup, renderHook } from "@testing-library/react";
import type { ReactNode } from "react";
import { afterEach, beforeEach, describe, expect, it, vi } from "vitest";
import type { OpenAccount } from "@/sync/account";
import type { SyncEngine, SyncStatus } from "@/sync/engine";
import { FIRST_PULL_CAP_MS, useFirstPull } from "./first-pull";

const cursorRead = vi.hoisted(() => ({ fn: (): Promise<string> => Promise.resolve("0") }));
vi.mock("@/sync/db", () => ({ readCursor: () => cursorRead.fn() }));

function fakeEngine(initial: SyncStatus) {
  let status = initial;
  const listeners = new Set<() => void>();
  const engine = {
    status: () => status,
    subscribe: (l: () => void) => {
      listeners.add(l);
      return () => listeners.delete(l);
    },
  } as unknown as SyncEngine;
  const set = (s: SyncStatus) => {
    status = s;
    for (const l of listeners) l();
  };
  return { engine, set };
}

const never = <T,>() => new Promise<T>(() => {});

function mount(engine: SyncEngine, extra?: () => void, local = false) {
  const client = new QueryClient({ defaultOptions: { queries: { retry: false } } });
  const account = {
    kind: "open",
    ...(local ? { local: true } : {}),
    user: { id: "u1" },
    db: {},
    engine,
  } as unknown as OpenAccount;
  const wrapper = ({ children }: { children: ReactNode }) => (
    <QueryClientProvider client={client}>{children}</QueryClientProvider>
  );
  return renderHook(
    () => {
      extra?.();
      return useFirstPull(account);
    },
    { wrapper },
  );
}

// A local read under the same key prefix, slow or never answered.
const slowRead = (read: () => Promise<number>) => () =>
  useQuery({ queryKey: ["local", "u1", "weighings"], queryFn: read, networkMode: "always" });

const flush = () => act(async () => {});
const advance = (ms: number) => act(() => vi.advanceTimersByTimeAsync(ms));

beforeEach(() => {
  vi.useFakeTimers({ toFake: ["setTimeout", "clearTimeout", "performance"] });
  cursorRead.fn = () => Promise.resolve("0");
});
afterEach(() => {
  cleanup();
  vi.useRealTimers();
});

describe("useFirstPull ends at its cap whatever the pull does", () => {
  it("an instance account's first run that never ends", async () => {
    const { engine } = fakeEngine("syncing");
    const { result } = mount(engine);
    await flush();
    expect(result.current).toBe(true);
    await advance(FIRST_PULL_CAP_MS);
    expect(result.current).toBe(false);
  });

  it("a first run that ends before the cap releases at once", async () => {
    const { engine, set } = fakeEngine("syncing");
    const { result } = mount(engine);
    await flush();
    act(() => set("idle"));
    await flush();
    expect(result.current).toBe(false);
  });

  it("a cap timer that fires a little early", async () => {
    // A browser truncates a fractional delay and its timer clock is not performance.now(): the
    // timer set for the cap may run just before it.
    const fake = globalThis.setTimeout;
    vi.spyOn(globalThis, "setTimeout").mockImplementation(((fn: () => void, ms = 0) =>
      fake(fn, Math.max(0, ms - 1))) as typeof setTimeout);
    const { engine } = fakeEngine("syncing");
    const { result } = mount(engine);
    await flush();
    expect(result.current).toBe(true);
    await advance(FIRST_PULL_CAP_MS - 0.5); // the early timer renders here, still short of the cap
    await advance(1000);
    expect(result.current).toBe(false);
  });

  it("a pull that fails", async () => {
    const { engine, set } = fakeEngine("syncing");
    const { result } = mount(engine);
    await flush();
    act(() => set("failed"));
    await flush();
    expect(result.current).toBe(false);
  });

  it("a local account never holds", async () => {
    const { engine } = fakeEngine("idle");
    const { result } = mount(engine, undefined, true);
    await flush();
    expect(result.current).toBe(false);
  });

  it("a cursor read that never answers", async () => {
    cursorRead.fn = never;
    const { engine } = fakeEngine("syncing");
    const { result } = mount(engine);
    await flush();
    expect(result.current).toBe(true);
    await advance(FIRST_PULL_CAP_MS);
    expect(result.current).toBe(false);
  });

  it("a cursor read that throws", async () => {
    cursorRead.fn = () => Promise.reject(new Error("idb"));
    const { engine } = fakeEngine("syncing");
    const { result } = mount(engine);
    await flush();
    await advance(FIRST_PULL_CAP_MS);
    expect(result.current).toBe(false);
  });

  it("a local read still running when the run ends", async () => {
    const { engine, set } = fakeEngine("syncing");
    const { result } = mount(engine, slowRead(never));
    await flush();
    act(() => set("idle"));
    await flush();
    expect(result.current).toBe(true); // the read may still bring a row
    await advance(FIRST_PULL_CAP_MS);
    expect(result.current).toBe(false);
  });

  it("a slow local read that answers before the cap releases with it", async () => {
    const { engine, set } = fakeEngine("syncing");
    const { result } = mount(
      engine,
      slowRead(() => new Promise((r) => setTimeout(() => r(1), 1000))),
    );
    await flush();
    act(() => set("idle"));
    await advance(1000);
    await advance(1); // the query cache tells its observers on the next tick
    expect(result.current).toBe(false);
  });
});

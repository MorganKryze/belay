import { afterEach, beforeEach, describe, expect, it, vi } from "vitest";
import { deleteAccount, postConsent } from "./api";
import { forgetConsent, keepConsent, keptConsent } from "./consent";
import { writeLastUser } from "@/sync/last-user";

const HERE = "https://belay.example";
const THERE = "https://other.example";
const AT = "2026-11-26T08:00:00.000Z";

// A minute after the tap, unless a test says otherwise.
beforeEach(() => vi.useFakeTimers({ now: Date.parse(AT) + 60_000, toFake: ["Date"] }));
afterEach(() => {
  localStorage.clear();
  vi.unstubAllGlobals();
  vi.useRealTimers();
});

describe("the consent kept on this device", () => {
  it("keeps one consent per origin and drops it for another version", () => {
    keepConsent(HERE, 1, AT);
    keepConsent(THERE, 3, AT);
    expect(keptConsent(HERE)).toEqual({ version: 1, at: AT });
    keepConsent(HERE, 2, "2026-11-27T08:00:00.000Z");
    expect(keptConsent(HERE)).toEqual({ version: 2, at: "2026-11-27T08:00:00.000Z" });
    expect(keptConsent(THERE)).toEqual({ version: 3, at: AT });
    forgetConsent(HERE);
    expect(keptConsent(HERE)).toBeNull();
    expect(keptConsent(THERE)).not.toBeNull();
  });

  it("remembers which account first claimed it", () => {
    keepConsent(HERE, 1, AT);
    expect(keptConsent(HERE)).toEqual({ version: 1, at: AT });
    keepConsent(HERE, 1, AT, "user-ada");
    expect(keptConsent(HERE)).toEqual({ version: 1, at: AT, account: "user-ada" });
  });

  it("forgets a tap no sign-in claimed within 10 minutes, and keeps a claimed one", () => {
    keepConsent(HERE, 1, AT);
    keepConsent(THERE, 1, AT, "user-ada");
    vi.setSystemTime(Date.parse(AT) + 10 * 60_000);
    expect(keptConsent(HERE)).toEqual({ version: 1, at: AT });
    vi.setSystemTime(Date.parse(AT) + 10 * 60_000 + 1);
    expect(keptConsent(HERE)).toBeNull();
    expect(localStorage.getItem("belay.consent")).not.toContain(HERE);
    expect(keptConsent(THERE)).toEqual({ version: 1, at: AT, account: "user-ada" });
  });

  it("reads nothing from an unreadable entry", () => {
    localStorage.setItem("belay.consent", "{not json");
    expect(keptConsent(HERE)).toBeNull();
    localStorage.setItem("belay.consent", JSON.stringify({ [HERE]: { version: "1", at: AT } }));
    expect(keptConsent(HERE)).toBeNull();
  });
});

describe("recording the kept consent", () => {
  const answering = (res: () => Response | Promise<Response>) => {
    const fetchMock = vi.fn(async () => res());
    vi.stubGlobal("fetch", fetchMock);
    return fetchMock;
  };

  it("sends its version and time, and says it is recorded on 204", async () => {
    const fetchMock = answering(() => new Response(null, { status: 204 }));
    expect(await postConsent({ version: 1, at: AT }, "user-ada")).toBe("recorded");
    const [url, init] = fetchMock.mock.calls[0] as unknown as [string, RequestInit];
    expect(url).toBe("/api/consent");
    expect(JSON.parse(String(init.body))).toEqual({ version: 1, at: AT, account: "user-ada" });
  });

  it("says it is outdated when the instance's notice changed (409)", async () => {
    answering(() => Response.json({ error: "consent_version" }, { status: 409 }));
    expect(await postConsent({ version: 1, at: AT }, "user-ada")).toBe("outdated");
  });

  it("says refused when the session is another account's (409 wrong_account)", async () => {
    answering(() => Response.json({ error: "wrong_account" }, { status: 409 }));
    expect(await postConsent({ version: 1, at: AT }, "user-ada")).toBe("refused");
  });

  it("says unreached for a 409 that is not the server's (a proxy's page)", async () => {
    answering(() => new Response("<html>Conflict</html>", { status: 409 }));
    expect(await postConsent({ version: 1, at: AT }, "user-ada")).toBe("unreached");
  });

  it("says deleted when the account is gone (410)", async () => {
    answering(() => Response.json({ error: "account_deleted" }, { status: 410 }));
    expect(await postConsent({ version: 1, at: AT }, "user-ada")).toBe("deleted");
  });

  it("says unreached for a 410 that is not the server's deletion (a proxy's page)", async () => {
    answering(() => new Response("<html>Gone</html>", { status: 410 }));
    expect(await postConsent({ version: 1, at: AT }, "user-ada")).toBe("unreached");
  });

  it("says unreached offline or on a server error", async () => {
    answering(() => {
      throw new TypeError("Failed to fetch");
    });
    expect(await postConsent({ version: 1, at: AT }, "user-ada")).toBe("unreached");
    answering(() => new Response(null, { status: 502 }));
    expect(await postConsent({ version: 1, at: AT }, "user-ada")).toBe("unreached");
  });
});

describe("deleting the account", () => {
  const answering = (status: number, json?: unknown) => {
    const fetchMock = vi.fn(async () =>
      json === undefined ? new Response(null, { status }) : Response.json(json, { status }),
    );
    vi.stubGlobal("fetch", fetchMock);
    return fetchMock;
  };

  it("names the account the screen shows", async () => {
    const fetchMock = answering(204);
    await deleteAccount("user-ada");
    const [, init] = fetchMock.mock.calls[0] as unknown as [string, RequestInit];
    expect(JSON.parse(init.body as string)).toEqual({ account: "user-ada" });
  });

  it("is done on 204, and on the server's 410 when a lost 204 is retried", async () => {
    answering(204);
    expect(await deleteAccount("user-ada")).toBe("deleted");
    writeLastUser({ id: "user-ada", displayName: "Ada" });
    answering(410, { error: "account_deleted" });
    expect(await deleteAccount("user-ada")).toBe("deleted");
  });

  it("reads the server's 410 as another account's when the browser's cookie is another one's", async () => {
    writeLastUser({ id: "user-bea", displayName: "Bea" });
    answering(410, { error: "account_deleted" });
    expect(await deleteAccount("user-ada")).toBe("wrong_account");
  });

  it("fails on a proxy's 410, a server error or offline", async () => {
    answering(410);
    expect(await deleteAccount("user-ada")).toBe("failed");
    answering(500);
    expect(await deleteAccount("user-ada")).toBe("failed");
    vi.stubGlobal(
      "fetch",
      vi.fn(async () => {
        throw new TypeError("Failed to fetch");
      }),
    );
    expect(await deleteAccount("user-ada")).toBe("failed");
  });

  it("says when the session is another account's (409 wrong_account)", async () => {
    answering(409, { error: "wrong_account" });
    expect(await deleteAccount("user-ada")).toBe("wrong_account");
  });
});

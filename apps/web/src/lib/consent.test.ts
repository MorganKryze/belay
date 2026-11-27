import { afterEach, describe, expect, it, vi } from "vitest";
import { deleteAccount, postConsent } from "./api";
import { forgetConsent, keepConsent, keptConsent } from "./consent";

const HERE = "https://belay.example";
const THERE = "https://other.example";
const AT = "2026-11-26T08:00:00.000Z";

afterEach(() => {
  localStorage.clear();
  vi.unstubAllGlobals();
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
  it("is done on 204, and on 410 when a lost 204 is retried", async () => {
    for (const status of [204, 410]) {
      vi.stubGlobal(
        "fetch",
        vi.fn(async () => new Response(null, { status })),
      );
      await expect(deleteAccount()).resolves.toBeUndefined();
    }
  });

  it("throws on any other answer, so the screen can say it failed", async () => {
    vi.stubGlobal(
      "fetch",
      vi.fn(async () => new Response(null, { status: 500 })),
    );
    await expect(deleteAccount()).rejects.toThrow();
  });
});

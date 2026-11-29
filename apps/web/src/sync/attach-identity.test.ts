import { afterEach, beforeEach, describe, expect, it, vi } from "vitest";
import { keepConsent, keptConsent } from "@/lib/consent";
import { setNativeSession } from "@/lib/platform";
import { attachIdentity, logoutAttach, recordAttachConsent } from "./attach";

const ORIGIN = "https://belay.test";
const fetchMock = vi.fn();
const AT = new Date().toISOString();

beforeEach(() => {
  vi.stubGlobal("Capacitor", { isNativePlatform: () => true, getPlatform: () => "android" });
  vi.stubGlobal("fetch", fetchMock);
  localStorage.setItem("belay.instance", ORIGIN);
  localStorage.setItem("belay.localId", "local-1");
  setNativeSession({ token: () => "tok", forget: async () => {} });
});
afterEach(() => {
  localStorage.clear();
  vi.unstubAllGlobals();
  fetchMock.mockReset();
});

const url = (i = 0) => fetchMock.mock.calls[i]![0] as string;

describe("the attach's identity", () => {
  it("reads the account the sheet signed in, while the store is still local", async () => {
    fetchMock.mockResolvedValue(Response.json({ id: "ada", displayName: "Ada" }));
    expect(await attachIdentity()).toEqual({ id: "ada", displayName: "Ada" });
    expect(url()).toBe(`${ORIGIN}/api/me`);
  });

  it("tells a refused session from an unreached server", async () => {
    fetchMock.mockResolvedValueOnce(new Response(null, { status: 401 }));
    expect(await attachIdentity()).toBe("refused");
    fetchMock.mockResolvedValueOnce(new Response(null, { status: 502 }));
    expect(await attachIdentity()).toBe("unreached");
    fetchMock.mockRejectedValueOnce(new TypeError("offline"));
    expect(await attachIdentity()).toBe("unreached");
    fetchMock.mockResolvedValueOnce(Response.json({ nope: 1 }));
    expect(await attachIdentity()).toBe("unreached");
    fetchMock.mockResolvedValueOnce(Response.json({ id: "ada" }));
    expect(await attachIdentity()).toEqual({ id: "ada", displayName: "" });
  });
});

describe("the attach's consent", () => {
  it("posts the tap for this account and hands back what the server recorded", async () => {
    keepConsent(ORIGIN, 1, AT);
    fetchMock.mockResolvedValue(new Response(null, { status: 204 }));
    expect(await recordAttachConsent("ada")).toEqual({ version: 1, at: AT });
    expect(url()).toBe(`${ORIGIN}/api/consent`);
    expect(JSON.parse(fetchMock.mock.calls[0]![1].body as string)).toEqual({
      version: 1,
      at: AT,
      account: "ada",
    });
    expect(keptConsent(ORIGIN)).toBeNull();
  });

  it("gives nothing with no tap, another account's tap, or a refusal", async () => {
    expect(await recordAttachConsent("ada")).toBeNull();
    keepConsent(ORIGIN, 1, AT, "bob");
    expect(await recordAttachConsent("ada")).toBeNull();
    expect(keptConsent(ORIGIN)).toBeNull();
    keepConsent(ORIGIN, 1, AT);
    fetchMock.mockResolvedValue(Response.json({ error: "consent_version" }, { status: 409 }));
    expect(await recordAttachConsent("ada")).toBeNull();
    expect(fetchMock).toHaveBeenCalledOnce();
  });
});

describe("the attach's sign-out", () => {
  it("posts the sign-out to the instance while local, and ignores where it points", async () => {
    fetchMock.mockResolvedValue(Response.json({ redirectTo: "https://idp.example/logout" }));
    await logoutAttach();
    expect(url()).toBe(`${ORIGIN}/auth/logout`);
    expect((fetchMock.mock.calls[0]![1] as RequestInit).method).toBe("POST");
  });

  it("an unreached instance throws nothing", async () => {
    fetchMock.mockRejectedValue(new TypeError("offline"));
    await expect(logoutAttach()).resolves.toBeUndefined();
  });
});

import { IDBFactory } from "fake-indexeddb";
import { cleanup, fireEvent, screen, waitFor } from "@testing-library/react";
import { afterEach, beforeEach, describe, expect, it, vi } from "vitest";
import i18n from "../i18n";
import { keptConsent } from "../lib/consent";
import { fakeApi } from "../test/fake-api";
import { renderRoute } from "../test/render-route";
import { ADA } from "../test/seed";

const assign = vi.fn();
let instance: () => Promise<Response>;

// The fake server, plus the instance's public notice.
function serve(options: Parameters<typeof fakeApi>[0]) {
  const api = fakeApi(options);
  vi.stubGlobal(
    "fetch",
    vi.fn(async (input: RequestInfo | URL, init?: RequestInit) =>
      String(input) === "/api/instance" ? instance() : api.fetchMock(input, init),
    ),
  );
  return api;
}
const notice = async () =>
  Response.json({
    consentVersion: 3,
    privacy: { operatorName: "Camille", contact: "mailto:privacy@example.org", backupDays: 7 },
  });
// The signed-in notice has a way back of its own: it is what tells it from the sign-in's.
const again = async () => {
  await screen.findByRole("link", { name: "Back" });
  return accept();
};
const accept = () => screen.findByRole("button", { name: "I agree" });

beforeEach(() => {
  indexedDB = new IDBFactory();
  instance = notice;
  assign.mockClear();
  vi.stubGlobal("location", { ...window.location, assign });
});
afterEach(async () => {
  cleanup();
  localStorage.clear();
  vi.unstubAllGlobals();
  await i18n.changeLanguage("en");
});

describe("the consent page signed out", () => {
  it("shows the instance's notice and sends « I agree » to the sign-in, back to where it was asked", async () => {
    serve({ me: null });
    renderRoute("/consent?returnTo=/workouts");
    expect(await screen.findByText("Camille", { exact: false })).toBeTruthy();
    fireEvent.click(await accept());
    await waitFor(() => expect(assign).toHaveBeenCalledWith("/auth/login?returnTo=%2Fworkouts"));
    expect(keptConsent(window.location.origin)).toMatchObject({ version: 3 });
  });

  it("keeps nothing and goes back when refused", async () => {
    serve({ me: null });
    const router = renderRoute("/consent?returnTo=/workouts");
    await accept();
    fireEvent.click(screen.getByRole("button", { name: "Decline" }));
    await waitFor(() => expect(router.state.location.pathname).not.toBe("/consent"));
    expect(keptConsent(window.location.origin)).toBeNull();
  });

  it("says the instance is unreachable and tries again on request", async () => {
    instance = async () => new Response("no", { status: 503 });
    serve({ me: null });
    renderRoute("/consent?returnTo=/");
    const alert = await screen.findByRole("alert");
    expect(alert.textContent).toBeTruthy();
    expect((await screen.findByRole("button", { name: "I agree" })).hasAttribute("disabled")).toBe(
      true,
    );
    instance = notice;
    fireEvent.click(screen.getByRole("button", { name: /retry|try again/i }));
    await waitFor(() =>
      expect(screen.getByRole("button", { name: "I agree" }).hasAttribute("disabled")).toBe(false),
    );
  });
});

describe("the notice asked again of a signed-in account", () => {
  const refuse = () => ({
    sync: async () => Response.json({ error: "consent_required" }, { status: 403 }),
  });

  it("agrees as itself and syncs, which sends the consent first", async () => {
    const consent = vi.fn(async () => new Response(null, { status: 204 }));
    serve({ me: ADA, ...refuse(), consent });
    renderRoute("/consent?returnTo=/");
    fireEvent.click(await accept());
    await waitFor(() =>
      expect(consent).toHaveBeenCalledWith(expect.objectContaining({ version: 3 })),
    );
  });

  it("refusing signs this device out and forgets the tap", async () => {
    const api = serve({ me: ADA, ...refuse() });
    renderRoute("/consent?returnTo=/");
    await again();
    fireEvent.click(screen.getByRole("button", { name: "Decline" }));
    await waitFor(() =>
      expect(api.fetchMock.mock.calls.some(([u]) => u === "/auth/logout")).toBe(true),
    );
    await waitFor(() => expect(assign).toHaveBeenCalled());
    expect(keptConsent(window.location.origin)).toBeNull();
  });

  it("says so when the sign-out fails", async () => {
    serve({
      me: ADA,
      ...refuse(),
      logout: async () => new Response("no", { status: 502 }),
    });
    renderRoute("/consent?returnTo=/");
    await again();
    fireEvent.click(screen.getByRole("button", { name: "Decline" }));
    expect((await screen.findByRole("alert")).textContent).toBeTruthy();
  });
});

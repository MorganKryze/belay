import { act, cleanup, fireEvent, render, screen, waitFor, within } from "@testing-library/react";
import { afterEach, beforeEach, describe, expect, it, vi } from "vitest";
import i18n from "@/i18n";
import type { OpenAccount } from "@/sync/account";

const history_ = vi.hoisted(() => ({ value: { workouts: [], sets: [] } as unknown }));
vi.mock("@/sync/account", () => ({
  useHistory: () => ({ data: history_.value, failureCount: 0 }),
}));
vi.mock("@/native/instance-setup", () => ({
  InstanceSetup: ({ onCancel }: { onCancel: () => void }) => (
    <div>
      <h1>Ton instance</h1>
      <button type="button" onClick={onCancel}>
        Annuler
      </button>
    </div>
  ),
}));

const { LocalAccountGroup } = await import("./local-group");

const replace = vi.fn();
const account = (erase: () => Promise<void>) =>
  ({
    kind: "open",
    local: true,
    user: { id: "x", displayName: "" },
    erase,
  }) as unknown as OpenAccount;

beforeEach(async () => {
  vi.stubGlobal("location", { ...window.location, replace });
  history_.value = { workouts: [], sets: [] };
  await i18n.changeLanguage("fr");
});
afterEach(async () => {
  cleanup();
  sessionStorage.clear();
  history.replaceState(null, "");
  vi.clearAllMocks();
  vi.unstubAllGlobals();
  await i18n.changeLanguage("en");
});

const eraseRow = () => screen.getByRole("button", { name: "Effacer les données de cet appareil" });
const confirm = () =>
  fireEvent.click(within(screen.getByRole("dialog")).getByRole("button", { name: "Effacer" }));

describe("local mode's Compte", () => {
  it("shows the notice, the project's privacy text and the two actions", () => {
    render(<LocalAccountGroup account={account(vi.fn())} />);
    expect(screen.getByText(/Android ne les sauvegarde pas/)).toBeTruthy();
    expect(screen.getByRole("link", { name: /^Confidentialité/ }).getAttribute("href")).toContain(
      "PRIVACY.md",
    );
    expect(screen.getByRole("button", { name: "Connecter à un serveur" })).toBeTruthy();
    expect(eraseRow()).toBeTruthy();
  });

  it("erases only once confirmed, then starts again on the first screen", async () => {
    const erase = vi.fn(async () => {});
    render(<LocalAccountGroup account={account(erase)} />);
    fireEvent.click(eraseRow());
    expect(erase).not.toHaveBeenCalled();
    confirm();
    await waitFor(() => expect(replace).toHaveBeenCalledWith("/"));
    expect(erase).toHaveBeenCalledOnce();
  });

  it("says a failed erase kept everything, after the restart", async () => {
    const erase = vi.fn(async () => {
      throw new Error("refused");
    });
    const first = render(<LocalAccountGroup account={account(erase)} />);
    fireEvent.click(eraseRow());
    confirm();
    await waitFor(() => expect(replace).toHaveBeenCalledWith("/settings"));
    first.unmount();
    render(<LocalAccountGroup account={account(erase)} />);
    expect(screen.getByRole("alert").textContent).toContain("Rien n’a été effacé");
  });

  it("asks to finish an open séance first, and erases nothing", () => {
    const now = new Date().toISOString();
    history_.value = {
      workouts: [{ id: "w", code: "A", startedAt: now, endedAt: null, removed: false }],
      sets: [{ id: "s", workoutId: "w", doneAt: now, removed: false }],
    };
    const erase = vi.fn();
    render(<LocalAccountGroup account={account(erase)} />);
    fireEvent.click(eraseRow());
    expect(screen.getByRole("dialog", { name: "Termine ta séance d’abord" })).toBeTruthy();
    expect(screen.queryByRole("button", { name: "Effacer" })).toBeNull();
    expect(erase).not.toHaveBeenCalled();
  });

  it("leads to the address, and Back returns to Réglages", async () => {
    render(<LocalAccountGroup account={account(vi.fn())} />);
    fireEvent.click(screen.getByRole("button", { name: "Connecter à un serveur" }));
    expect(screen.getByRole("heading", { name: "Ton instance" })).toBeTruthy();
    await act(async () => {
      history.back();
      await new Promise((r) => setTimeout(r, 50));
    });
    await waitFor(() => expect(eraseRow()).toBeTruthy());
  });
});

describe("a failed erase's message", () => {
  it("stays through a second mount, and goes once the person tries again", () => {
    sessionStorage.setItem("belay.localEraseFailed", "1");
    const first = render(<LocalAccountGroup account={account(vi.fn())} />);
    first.unmount();
    render(<LocalAccountGroup account={account(vi.fn())} />);
    expect(screen.getByRole("alert").textContent).toContain("Rien n’a été effacé");
    fireEvent.click(eraseRow());
    expect(screen.queryByRole("alert")).toBeNull();
    expect(sessionStorage.getItem("belay.localEraseFailed")).toBeNull();
  });
});

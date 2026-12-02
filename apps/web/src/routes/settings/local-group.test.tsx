import { act, cleanup, fireEvent, render, screen, waitFor, within } from "@testing-library/react";
import { afterEach, beforeEach, describe, expect, it, vi } from "vitest";
import i18n from "@/i18n";
import { markAttachFailed } from "@/lib/attach-marks";
import type { OpenAccount } from "@/sync/account";

const history_ = vi.hoisted(() => ({
  value: { workouts: [], sets: [] } as unknown,
  failed: false,
}));
vi.mock("@/sync/account", () => ({
  useHistory: () =>
    history_.failed
      ? { data: undefined, failureCount: 1 }
      : { data: history_.value, failureCount: 0 },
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

const exporting = vi.hoisted(() => ({ run: vi.fn() }));
vi.mock("./data-group", () => ({
  exportAccount: (...a: unknown[]) => exporting.run(...a),
  SaveFailed: class SaveFailed extends Error {},
}));

const { LocalAccountGroup } = await import("./local-group");

const replace = vi.fn();
const props = (erase: () => Promise<void>) => ({ erase, account: account(erase) });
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
  history_.failed = false;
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
    render(<LocalAccountGroup {...props(vi.fn())} />);
    expect(screen.getByText(/Android ne les sauvegarde pas/)).toBeTruthy();
    expect(screen.getByRole("link", { name: /^Confidentialité/ }).getAttribute("href")).toContain(
      "PRIVACY.md",
    );
    expect(screen.getByRole("button", { name: "Connecter à un serveur" })).toBeTruthy();
    expect(eraseRow()).toBeTruthy();
  });

  it("says who must update while a resume waits for the instance's version", () => {
    const mark = { account: "u", origin: "https://b.example", batchSize: 500, state: "offline" };
    localStorage.setItem("belay.attach", JSON.stringify(mark));
    const held = { ...account(vi.fn()), attachHeld: "instance-behind" } as OpenAccount;
    const { rerender } = render(<LocalAccountGroup erase={vi.fn()} account={held} />);
    expect(screen.getByText(/Ton instance doit être mise à jour/)).toBeTruthy();
    // « Pas maintenant » or an abandon drops the mark: the line goes with it.
    localStorage.removeItem("belay.attach");
    rerender(<LocalAccountGroup erase={vi.fn()} account={held} />);
    expect(screen.queryByText(/Ton instance doit être mise à jour/)).toBeNull();
  });

  it("erases only once confirmed, then starts again on the first screen", async () => {
    const erase = vi.fn(async () => {});
    render(<LocalAccountGroup {...props(erase)} />);
    fireEvent.click(eraseRow());
    expect(erase).not.toHaveBeenCalled();
    confirm();
    await waitFor(() => expect(replace).toHaveBeenCalledWith("/"));
    expect(erase).toHaveBeenCalledOnce();
  });

  it("ends on a final screen when the erase fails, which says it finishes at the next launch and offers no retry", async () => {
    const erase = vi.fn(async () => {
      throw new Error("refused");
    });
    render(<LocalAccountGroup {...props(erase)} />);
    fireEvent.click(eraseRow());
    confirm();
    expect((await screen.findByRole("alert")).textContent).toContain(
      "il se terminera au prochain lancement",
    );
    expect(replace).not.toHaveBeenCalled();
    expect(screen.queryByRole("button", { name: /^Effacer/ })).toBeNull();
    expect(screen.queryByRole("button", { name: "Connecter à un serveur" })).toBeNull();
    expect(screen.getByRole("heading", { name: /L’effacement n’a pas abouti/ })).toBeTruthy();
  });

  it("refuses the erase when the séances cannot be read, and says why", () => {
    history_.failed = true;
    const erase = vi.fn();
    render(<LocalAccountGroup {...props(erase)} />);
    fireEvent.click(eraseRow());
    expect(screen.getByRole("dialog").textContent).toContain("n’a pas pu lire tes séances");
    expect(screen.queryByRole("button", { name: "Effacer" })).toBeNull();
    expect(erase).not.toHaveBeenCalled();
  });

  it("offers the erase on a store that never opened, with no instance sign-out", async () => {
    const erase = vi.fn(async () => {});
    render(<LocalAccountGroup erase={erase} account={null} />);
    expect(screen.getByText(/Android ne les sauvegarde pas/)).toBeTruthy();
    expect(screen.getByRole("button", { name: "Connecter à un serveur" })).toBeTruthy();
    fireEvent.click(eraseRow());
    confirm();
    await waitFor(() => expect(replace).toHaveBeenCalledWith("/"));
  });

  it("asks to finish an open séance first, and erases nothing", () => {
    const now = new Date().toISOString();
    history_.value = {
      workouts: [{ id: "w", code: "A", startedAt: now, endedAt: null, removed: false }],
      sets: [{ id: "s", workoutId: "w", doneAt: now, removed: false }],
    };
    const erase = vi.fn();
    render(<LocalAccountGroup {...props(erase)} />);
    fireEvent.click(eraseRow());
    expect(screen.getByRole("dialog", { name: "Termine ta séance d’abord" })).toBeTruthy();
    expect(screen.queryByRole("button", { name: "Effacer" })).toBeNull();
    expect(erase).not.toHaveBeenCalled();
  });

  it("asks to finish an open séance before the address", () => {
    const now = new Date().toISOString();
    history_.value = {
      workouts: [{ id: "w", code: "A", startedAt: now, endedAt: null, removed: false }],
      sets: [{ id: "s", workoutId: "w", doneAt: now, removed: false }],
    };
    render(<LocalAccountGroup {...props(vi.fn())} />);
    fireEvent.click(screen.getByRole("button", { name: "Connecter à un serveur" }));
    expect(screen.getByRole("dialog", { name: "Termine ta séance d’abord" })).toBeTruthy();
    expect(screen.queryByRole("heading", { name: "Ton instance" })).toBeNull();
  });

  for (const reason of ["expired", "denied", "unavailable"] as const)
    it(`says a sign-in begun here did not succeed (${reason}), once`, () => {
      markAttachFailed(reason);
      render(<LocalAccountGroup {...props(vi.fn())} />);
      expect(screen.getByRole("alert").textContent).toBe(i18n.t(`signin.${reason}`));
      cleanup();
      render(<LocalAccountGroup {...props(vi.fn())} />);
      expect(screen.queryByRole("alert")).toBeNull();
    });

  it("leads to the address, and Back returns to Réglages", async () => {
    render(<LocalAccountGroup {...props(vi.fn())} />);
    fireEvent.click(screen.getByRole("button", { name: "Connecter à un serveur" }));
    expect(screen.getByRole("heading", { name: "Ton instance" })).toBeTruthy();
    await act(async () => {
      history.back();
      await new Promise((r) => setTimeout(r, 50));
    });
    await waitFor(() => expect(eraseRow()).toBeTruthy());
  });

  describe("the export offered in the erase sheet", () => {
    const open = () => {
      render(<LocalAccountGroup {...props(vi.fn(async () => {}))} />);
      fireEvent.click(eraseRow());
      return screen.getByRole("dialog");
    };
    const exportFirst = (sheet: HTMLElement) =>
      fireEvent.click(within(sheet).getByRole("button", { name: "Exporter d’abord" }));

    it("keeps the sheet open and Effacer available after a saved export", async () => {
      exporting.run.mockResolvedValue({ name: "f.json", saved: "saved" });
      const sheet = open();
      exportFirst(sheet);
      await waitFor(() => expect(within(sheet).getByRole("status").textContent).toMatch(/f\.json/));
      expect(within(sheet).getByRole("button", { name: "Effacer" })).toBeTruthy();
    });

    it("says nothing was saved when the picker is cancelled", async () => {
      exporting.run.mockResolvedValue({ name: "f.json", saved: "cancelled" });
      const sheet = open();
      exportFirst(sheet);
      await waitFor(() =>
        expect(within(sheet).getByRole("status").textContent).toBe("Aucun fichier enregistré."),
      );
    });

    it("says the export failed, or the write was refused", async () => {
      exporting.run.mockRejectedValueOnce(new Error("x"));
      const sheet = open();
      exportFirst(sheet);
      await waitFor(() => expect(within(sheet).getByRole("alert").textContent).toMatch(/export/i));
      const { SaveFailed } = await import("./data-group");
      exporting.run.mockRejectedValueOnce(new SaveFailed());
      exportFirst(sheet);
      await waitFor(() =>
        expect(within(sheet).getByRole("alert").textContent).toMatch(/pas pu être enregistré/),
      );
    });

    it("offers no export when this device's store never opened", () => {
      render(<LocalAccountGroup erase={vi.fn(async () => {})} account={null} />);
      fireEvent.click(eraseRow());
      expect(screen.queryByRole("button", { name: "Exporter d’abord" })).toBeNull();
    });
  });
});

import { act, cleanup, fireEvent, render, screen, waitFor } from "@testing-library/react";
import { IDBFactory } from "fake-indexeddb";
import { afterEach, beforeAll, beforeEach, describe, expect, it, vi } from "vitest";
import i18n from "@/i18n";
import { readLocalId } from "@/lib/local-mode";
import { fakeApi } from "@/test/fake-api";
import { renderRoute } from "@/test/render-route";

const replace = vi.fn();
const asAndroid = () =>
  vi.stubGlobal("Capacitor", { isNativePlatform: () => true, getPlatform: () => "android" });

// The chunk compiles once, ahead: its first transform can outlast a test's wait. Capacitor's
// core loads first too: on its first load it rewrites the `Capacitor` global as a browser's, and
// a lazy chunk loading it in the middle of a test would turn that test's Android stub into the web.
beforeAll(async () => {
  await import("@capacitor/core");
  await import("./welcome");
}, 30_000);

beforeEach(async () => {
  indexedDB = new IDBFactory();
  vi.stubGlobal("location", { ...window.location, replace });
  await i18n.changeLanguage("fr");
});
afterEach(async () => {
  cleanup();
  localStorage.clear();
  history.replaceState(null, "");
  vi.restoreAllMocks();
  vi.clearAllMocks();
  vi.unstubAllGlobals();
  await i18n.changeLanguage("en");
});

const local = () => screen.findByRole("button", { name: /^Utilisation locale/ });
const server = () => screen.findByRole("button", { name: /^Connecter à un serveur/ });

describe("the Android first screen", () => {
  it("says a deleted account was erased, above the choices, and only then", async () => {
    asAndroid();
    const { FirstScreen } = await import("./welcome");
    const { unmount } = render(<FirstScreen deleted />);
    expect(screen.getByRole("status").textContent).toBe(
      "Ce compte a été supprimé\u202f: ses données ont été effacées de cet appareil.",
    );
    expect(await local()).toBeTruthy();
    unmount();
    render(<FirstScreen />);
    expect(screen.queryByRole("status")).toBeNull();
  });

  it("offers local mode first, recommended, and the server after it, with nothing fetched", async () => {
    asAndroid();
    const { fetchMock } = fakeApi();
    renderRoute("/");
    expect(await screen.findByRole("heading", { level: 1, name: "Bienvenue dans Belay" }));
    const [first, second] = screen.getAllByRole("button", {
      name: /^(Utilisation locale|Connecter à un serveur)/,
    });
    expect(first!.textContent).toContain("Recommandé");
    expect(second!.textContent).not.toContain("Recommandé");
    expect(fetchMock).not.toHaveBeenCalled();
  });

  it("local mode keeps a local id and starts the app again, with nothing fetched", async () => {
    asAndroid();
    const { fetchMock } = fakeApi();
    renderRoute("/");
    fireEvent.click(await local());
    await waitFor(() => expect(replace).toHaveBeenCalledWith("/"));
    expect(readLocalId()).not.toBeNull();
    expect(fetchMock).not.toHaveBeenCalled();
  });

  it("the server leads to the address, and Back returns to the cards", async () => {
    asAndroid();
    fakeApi();
    renderRoute("/");
    fireEvent.click(await server());
    expect(await screen.findByRole("heading", { level: 1, name: "Ton instance" })).toBeTruthy();
    expect(readLocalId()).toBeNull();
    act(() => {
      history.replaceState(null, "");
      window.dispatchEvent(new PopStateEvent("popstate"));
    });
    expect(await local()).toBeTruthy();
  });

  it("a local account opening shows the loader, never the cards", async () => {
    asAndroid();
    fakeApi();
    localStorage.setItem("belay.localId", "0199c3a2-7b1e-7cc0-8f3e-2d4b5a6c7d8f");
    // Loaded already, so the cards would show at once if the screen offered them while the store opens.
    await import("./welcome");
    let shown = false;
    const watch = new MutationObserver(() => {
      shown ||= document.body.textContent.includes("Bienvenue dans Belay");
    });
    watch.observe(document.body, { childList: true, subtree: true, characterData: true });
    renderRoute("/");
    expect(await screen.findByRole("button", { name: /^Pesée/ })).toBeTruthy();
    watch.disconnect();
    expect(shown).toBe(false);
  });

  it("in a browser, still offers the sign-in and no local mode", async () => {
    fakeApi();
    renderRoute("/");
    expect(await screen.findByRole("link", { name: "Se connecter" })).toBeTruthy();
    expect(screen.queryByRole("button", { name: /^Utilisation locale/ })).toBeNull();
  });

  it("a local store that cannot open says so, never a loader for good", async () => {
    asAndroid();
    fakeApi();
    localStorage.setItem("belay.localId", "0199c3a2-7b1e-7cc0-8f3e-2d4b5a6c7d8f");
    vi.spyOn(indexedDB, "open").mockImplementation(() => {
      throw new DOMException("refused", "InvalidStateError");
    });
    renderRoute("/");
    expect(await screen.findByText(/ne permet pas à Belay d’enregistrer/)).toBeTruthy();
  });

  it("Back from the address puts the focus on Connecter à un serveur", async () => {
    asAndroid();
    fakeApi();
    renderRoute("/");
    fireEvent.click(await server());
    await screen.findByRole("heading", { level: 1, name: "Ton instance" });
    act(() => {
      history.replaceState(null, "");
      window.dispatchEvent(new PopStateEvent("popstate"));
    });
    const card = await server();
    await waitFor(() => expect(document.activeElement).toBe(card));
  });

  it("the iPhone's web build keeps the address step, with no local mode", async () => {
    vi.stubGlobal("Capacitor", { isNativePlatform: () => true, getPlatform: () => "ios" });
    fakeApi();
    renderRoute("/");
    expect(await screen.findByRole("heading", { level: 1, name: "Ton instance" })).toBeTruthy();
    expect(screen.queryByRole("button", { name: /^Utilisation locale/ })).toBeNull();
  });

  it("storage that refuses the local id says so, and the card is busy meanwhile", async () => {
    asAndroid();
    fakeApi();
    renderRoute("/");
    const card = await local();
    vi.spyOn(Storage.prototype, "setItem").mockImplementation(() => {
      throw new DOMException("full", "QuotaExceededError");
    });
    fireEvent.click(card);
    expect(card.getAttribute("aria-busy")).toBe("true");
    expect((await screen.findByRole("alert")).textContent).toBe(
      "Belay ne peut pas enregistrer sur ce téléphone. Réessaie.",
    );
    expect(card.getAttribute("aria-busy")).toBeNull();
    expect(replace).not.toHaveBeenCalled();
  });

  it("the first screen has no tabs and no top bar to leave it by", async () => {
    asAndroid();
    fakeApi();
    renderRoute("/");
    await local();
    expect(screen.queryByRole("navigation")).toBeNull();
    expect(screen.queryByRole("link", { name: "Outils" })).toBeNull();
  });
});

describe("the first screen while an earlier erase is finishing", () => {
  it("says so and keeps « Utilisation locale » off until the erase lands", async () => {
    asAndroid();
    fakeApi();
    localStorage.setItem(
      "belay.localErasing",
      JSON.stringify(["0192c3d4-0000-7000-8000-00000000000a"]),
    );
    const spy = vi.spyOn(indexedDB, "deleteDatabase").mockImplementation(() => {
      throw new DOMException("refused", "UnknownError");
    });
    renderRoute("/");
    expect(await screen.findByText(/Un effacement se termine/)).toBeTruthy();
    const button = await local();
    expect(button.hasAttribute("disabled")).toBe(true);
    expect((await server()).hasAttribute("disabled")).toBe(true);
    fireEvent.click(button);
    expect(readLocalId()).toBeNull();
    expect(replace).not.toHaveBeenCalled();
    spy.mockRestore();
  });
});

describe("the first screen with only a delete left to finish", () => {
  it("offers « Utilisation locale » and says nothing", async () => {
    asAndroid();
    fakeApi();
    localStorage.setItem(
      "belay.localErasing",
      JSON.stringify([{ id: "0192c3d4-0000-7000-8000-00000000000a", cleaned: true }]),
    );
    vi.spyOn(indexedDB, "deleteDatabase").mockImplementation(() => {
      throw new DOMException("refused", "UnknownError");
    });
    renderRoute("/");
    const button = await local();
    expect(button.hasAttribute("disabled")).toBe(false);
    expect(screen.queryByText(/Un effacement se termine/)).toBeNull();
    fireEvent.click(button);
    await waitFor(() => expect(replace).toHaveBeenCalledWith("/"));
    expect(readLocalId()).not.toBeNull();
  });
});

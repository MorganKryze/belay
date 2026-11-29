import { act, cleanup, fireEvent, screen, waitFor } from "@testing-library/react";
import { IDBFactory } from "fake-indexeddb";
import { afterEach, beforeEach, describe, expect, it, vi } from "vitest";
import i18n from "@/i18n";
import { readLocalId } from "@/lib/local-mode";
import { fakeApi } from "@/test/fake-api";
import { renderRoute } from "@/test/render-route";

const replace = vi.fn();
const asAndroid = () =>
  vi.stubGlobal("Capacitor", { isNativePlatform: () => true, getPlatform: () => "android" });

beforeEach(async () => {
  indexedDB = new IDBFactory();
  vi.stubGlobal("location", { ...window.location, replace });
  await i18n.changeLanguage("fr");
});
afterEach(async () => {
  cleanup();
  localStorage.clear();
  history.replaceState(null, "");
  vi.clearAllMocks();
  vi.unstubAllGlobals();
  await i18n.changeLanguage("en");
});

const local = () => screen.findByRole("button", { name: /^Utilisation locale/ });
const server = () => screen.findByRole("button", { name: /^Connecter à un serveur/ });

describe("the Android first screen", () => {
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
});

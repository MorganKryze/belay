import {
  createMemoryHistory,
  createRootRoute,
  createRoute,
  createRouter,
  RouterProvider,
} from "@tanstack/react-router";
import { cleanup, fireEvent, render, screen } from "@testing-library/react";
import { IDBFactory } from "fake-indexeddb";
import { keepConsent } from "@/lib/consent";
import { afterEach, beforeEach, describe, expect, it, vi } from "vitest";
import i18n from "@/i18n";
import { setNativeSession, writeInstance } from "@/lib/platform";
import { renderRoute } from "@/test/render-route";
import type { SignInResult } from "./session";
import { SignInStep } from "./sign-in-step";

// The system sheet and the exchange live in the session module; the step only reads its answer.
const { signIn } = vi.hoisted(() => ({
  signIn: vi.fn<(returnTo: string) => Promise<SignInResult>>(),
}));
vi.mock("@/native/session", () => ({ signIn }));
// Accueil's layout also mounts the rest alert on the phone; its plugin is not what these tests read.
vi.mock("@capacitor/local-notifications", () => ({
  LocalNotifications: { cancel: async () => {}, schedule: async () => {} },
}));

beforeEach(async () => {
  indexedDB = new IDBFactory();
  writeInstance("https://belay.test");
  // A tap on the notice kept from before: the sign-in still asks again.
  keepConsent("https://belay.test", 1, "2026-11-01T00:00:00.000Z");
  setNativeSession({ token: () => null, forget: async () => {} });
  await i18n.changeLanguage("fr");
});
afterEach(async () => {
  cleanup();
  localStorage.clear();
  vi.clearAllMocks();
  vi.unstubAllGlobals();
  await i18n.changeLanguage("en");
});

function show(props: Partial<Parameters<typeof SignInStep>[0]> = {}) {
  const root = createRootRoute({
    component: () => <SignInStep unreachable={false} {...props} />,
  });
  const router = createRouter({
    routeTree: root.addChildren([
      createRoute({
        getParentRoute: () => root,
        path: "/consent",
        validateSearch: (search: Record<string, unknown>) => ({
          returnTo: String(search.returnTo),
        }),
      }),
    ]),
    history: createMemoryHistory({ initialEntries: ["/"] }),
  });
  render(<RouterProvider router={router} />);
  return router;
}

const signInButton = () => screen.getByRole("button", { name: "Se connecter" });

describe("SignInStep", () => {
  it("shows the instance's host and the three ways on", async () => {
    show();
    expect(await screen.findByRole("heading", { level: 1, name: "Belay" })).toBeTruthy();
    expect(
      screen.getByText("Connecte-toi pour retrouver tes séances et ton suivi sur ce téléphone."),
    ).toBeTruthy();
    expect(signInButton().textContent).toBe("Se connecter");
    // The host the server named, the scheme left out, in its own emphasis.
    expect(screen.getByText("belay.test").tagName).toBe("STRONG");
    expect(screen.getByText("belay.test").parentElement!.textContent).toBe("Sur belay.test");
    expect(screen.getByRole("button", { name: "Changer d’instance" })).toBeTruthy();
    const tools = screen.getByRole("link", { name: "Utiliser les outils sans compte" });
    expect(tools.getAttribute("href")).toBe("/tools");
    expect(screen.queryByRole("alert")).toBeNull();
    expect(screen.queryByRole("status")).toBeNull();
  });

  it("Se connecter opens the instance's notice, a tap kept from before included", async () => {
    const router = show();
    await screen.findByRole("heading", { level: 1, name: "Belay" });
    fireEvent.click(signInButton());
    await vi.waitFor(() => expect(router.state.location.pathname).toBe("/consent"));
    expect(router.state.location.search).toEqual({ returnTo: "/" });
    expect(signIn).not.toHaveBeenCalled();
  });

  it.each([
    [
      "denied",
      "Ton compte n’a pas accès à Belay. Demande l’accès à la personne qui gère cette instance.",
    ],
    ["expired", "La connexion a pris trop de temps. Réessaie."],
    ["unavailable", "La connexion est indisponible pour le moment. Réessaie dans un instant."],
    ["failed", "La connexion n’a pas abouti. Réessaie."],
  ] as const)(
    "a failure brought back by Accueil shows its signin line: %s",
    async (reason, line) => {
      show({ failure: reason });
      expect((await screen.findByRole("alert")).textContent).toBe(line);
      expect(signInButton()).toBeTruthy();
    },
  );

  it("an unreachable instance shows the server line, the button still there", async () => {
    show({ unreachable: true });
    expect((await screen.findByRole("status")).textContent).toBe(
      "Le serveur est injoignable pour le moment.",
    );
    expect(signInButton()).toHaveProperty("disabled", false);
  });

  it("Changer d’instance opens the instance screen with the address, Annuler comes back", async () => {
    show();
    await screen.findByRole("heading", { level: 1, name: "Belay" });
    fireEvent.click(screen.getByRole("button", { name: "Changer d’instance" }));
    expect(await screen.findByRole("heading", { level: 1, name: "Ton instance" })).toBeTruthy();
    expect(screen.getByRole("textbox", { name: "Adresse de l’instance" })).toHaveProperty(
      "value",
      "belay.test",
    );
    fireEvent.click(screen.getByRole("button", { name: "Annuler" }));
    expect(await screen.findByRole("heading", { level: 1, name: "Belay" })).toBeTruthy();
    // Back on the link that opened it, for whoever moves by keyboard or VoiceOver.
    expect(document.activeElement).toBe(screen.getByRole("button", { name: "Changer d’instance" }));
    expect(signIn).not.toHaveBeenCalled();
  });
});

describe("Accueil signed out on the phone, an instance stored", () => {
  beforeEach(() => {
    vi.stubGlobal("Capacitor", { isNativePlatform: () => true });
  });

  it("shows the sign-in step in place of the web's sign-in link", async () => {
    const fetchMock = vi.fn(async () => new Response(null, { status: 401 }));
    vi.stubGlobal("fetch", fetchMock);
    renderRoute("/");
    expect(await screen.findByRole("button", { name: "Se connecter" })).toBeTruthy();
    expect(screen.getByText("belay.test")).toBeTruthy();
    expect(screen.queryByRole("link", { name: "Se connecter" })).toBeNull();
    expect(String((fetchMock.mock.calls[0] as unknown[])[0])).toBe("https://belay.test/api/me");
  });

  it("carries the failure Accueil was opened with", async () => {
    vi.stubGlobal(
      "fetch",
      vi.fn(async () => new Response(null, { status: 401 })),
    );
    renderRoute("/?signin=denied");
    expect((await screen.findByRole("alert")).textContent).toBe(
      "Ton compte n’a pas accès à Belay. Demande l’accès à la personne qui gère cette instance.",
    );
    expect(screen.getByRole("button", { name: "Se connecter" })).toBeTruthy();
  });

  it("a sign-in rejected at the provider forgets the tap kept for it", async () => {
    vi.stubGlobal(
      "fetch",
      vi.fn(async () => new Response(null, { status: 401 })),
    );
    renderRoute("/?signin=denied");
    await screen.findByRole("alert");
    expect(localStorage.getItem("belay.consent")).toBeNull();
  });

  it("says when the instance cannot be reached", async () => {
    vi.stubGlobal(
      "fetch",
      vi.fn(async () => {
        throw new TypeError("Failed to fetch");
      }),
    );
    renderRoute("/");
    // The layout has live regions of its own: the line is found by its words, then its role.
    const line = await screen.findByText("Le serveur est injoignable pour le moment.");
    expect(line.getAttribute("role")).toBe("status");
    expect(screen.getByRole("button", { name: "Se connecter" })).toBeTruthy();
  });
});

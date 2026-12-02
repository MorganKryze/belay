import { IDBFactory } from "fake-indexeddb";
import { cleanup, render, screen, within } from "@testing-library/react";
import { afterEach, describe, expect, it, vi } from "vitest";
import i18n from "../i18n";
import { fakeApi } from "../test/fake-api";
import { renderRoute } from "../test/render-route";
import { IphoneWay } from "./join";

const PRIVACY = {
  operatorName: "Camille Roux",
  operator: "mailto:camille@example.org",
  contact: null,
  support: "mailto:help@example.org",
  location: "France, Roubaix",
  backupDays: 30,
};

// Signed out, and the instance serving these settings.
function serve(privacy: Record<string, unknown>) {
  indexedDB = new IDBFactory();
  const api = fakeApi({ me: null });
  vi.stubGlobal(
    "fetch",
    vi.fn(async (input: RequestInfo | URL, init?: RequestInit) =>
      String(input) === "/api/instance"
        ? Response.json({ consentVersion: 1, privacy })
        : api.fetchMock(input, init),
    ),
  );
}
const main = () => screen.getByRole("main");
const region = (name: string) => screen.getByRole("region", { name });
const ready = () =>
  screen.findByText("Belay is a training log and weight tracker.", { exact: false });

afterEach(async () => {
  cleanup();
  vi.unstubAllGlobals();
  await i18n.changeLanguage("en");
});

describe("the join page", () => {
  it("names the parts in order", async () => {
    serve(PRIVACY);
    renderRoute("/join");
    await screen.findByText("Ask Camille Roux for an invitation.");
    expect(screen.getByRole("heading", { level: 1, name: "Join Belay" })).toBeTruthy();
    expect(
      within(main())
        .getAllByRole("heading", { level: 2 })
        .map((h) => h.textContent),
    ).toEqual(["Get an account", "On your phone or computer", "Before you join", "A problem?"]);
    const text = main().textContent ?? "";
    expect(text.indexOf("training log")).toBeLessThan(text.indexOf("Camille Roux"));
  });

  it("asks the operator for an invitation through the support contact first", async () => {
    serve(PRIVACY);
    renderRoute("/join");
    await ready();
    const account = region("Get an account");
    await within(account).findByText("Ask Camille Roux for an invitation.");
    expect(within(account).getByRole("link").getAttribute("href")).toBe("mailto:help@example.org");
    cleanup();
    serve({ ...PRIVACY, support: null });
    renderRoute("/join");
    const alone = await screen.findByRole("region", { name: "Get an account" });
    await within(alone).findByRole("link");
    expect(within(alone).getByRole("link").getAttribute("href")).toBe("mailto:camille@example.org");
  });

  it("says to ask the sender when no contact is served", async () => {
    serve({ ...PRIVACY, operator: null, support: null });
    renderRoute("/join");
    const account = await screen.findByRole("region", { name: "Get an account" });
    await within(account).findByText("Ask the person who sent you this link for an invitation.");
    expect(within(account).queryByRole("link")).toBeNull();
  });

  it("says the iPhone app is not distributed yet while no test link is set", async () => {
    serve(PRIVACY);
    renderRoute("/join");
    await ready();
    const ways = region("On your phone or computer");
    expect(ways.textContent).toContain("The iPhone app is not distributed yet.");
    expect(within(ways).queryByRole("link", { name: /test/i })).toBeNull();
  });

  it("gives the test link and its two steps once set", () => {
    render(
      <ul>
        <IphoneWay url="https://testflight.apple.com/join/abc" />
      </ul>,
    );
    expect(screen.getByText(/Install TestFlight from the App Store, then open/)).toBeTruthy();
    const link = screen.getByRole("link", { name: /iPhone app’s test link/ });
    expect(link.getAttribute("href")).toBe("https://testflight.apple.com/join/abc");
    expect(link.getAttribute("rel")).toBe("noopener noreferrer");
  });

  it("shows an operator name as text", async () => {
    serve({ ...PRIVACY, operatorName: "<b>x</b>" });
    renderRoute("/join");
    await screen.findAllByText("<b>x</b>", { exact: false });
    expect(main().querySelector("b")).toBeNull();
  });

  it("says the backup days at 1 and 2", async () => {
    serve({ ...PRIVACY, backupDays: 1 });
    renderRoute("/join");
    await screen.findByText("Backups kept 1 day.");
    cleanup();
    serve({ ...PRIVACY, backupDays: 2 });
    renderRoute("/join");
    await screen.findByText("Backups kept 2 days.");
  });

  it("says the operator's name is unset as the privacy page does", async () => {
    serve({});
    renderRoute("/join");
    await screen.findByText(
      /This instance is hosted by: Not provided by this instance’s operator\./,
    );
    await i18n.changeLanguage("fr");
    await screen.findByText(/Belay est un carnet d’entraînement/);
    expect(
      (await screen.findByRole("region", { name: "Avant de rejoindre" })).textContent,
    ).toContain("chiffre pas de bout en bout");
  });
});

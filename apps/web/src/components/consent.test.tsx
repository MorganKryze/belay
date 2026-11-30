import { cleanup, render, screen } from "@testing-library/react";
import { afterEach, beforeEach, describe, expect, it, vi } from "vitest";
import i18n from "@/i18n";
import { Consent } from "./consent";

const serve = (privacy: Record<string, unknown>) =>
  vi.stubGlobal(
    "fetch",
    vi.fn(async () => Response.json({ consentVersion: 1, privacy })),
  );

const parse = URL.parse;
beforeEach(async () => {
  await i18n.changeLanguage("fr");
  // An older Safari (before 17.4) has no URL.parse.
  // @ts-expect-error: removed on purpose
  delete URL.parse;
});
afterEach(async () => {
  URL.parse = parse;
  cleanup();
  vi.unstubAllGlobals();
  await i18n.changeLanguage("en");
});

const show = () =>
  render(<Consent origin="https://belay.test" onAccept={() => {}} onRefuse={() => {}} />);

describe("Consent's contacts", () => {
  it("reads them without URL.parse, the https one opening in a new tab", async () => {
    serve({
      operator: "https://camille.exemple.fr/",
      contact: "mailto:confidentialite@exemple.fr",
    });
    show();
    const site = await screen.findByRole("link", { name: /camille\.exemple\.fr/ });
    expect(site.getAttribute("target")).toBe("_blank");
    expect(site.textContent).toContain("(s’ouvre dans un nouvel onglet)");
    const mail = screen.getByRole("link", { name: "confidentialite@exemple.fr" });
    expect(mail.getAttribute("href")).toBe("mailto:confidentialite@exemple.fr");
  });

  it("shows a mailto that adds a recipient as plain text", async () => {
    serve({
      operator: "mailto:help@example.org%3Fbcc%3Devil%2540x.example",
      contact: "mailto:a@b.org,c@d.org",
    });
    show();
    expect(await screen.findByText(/bcc/)).toBeTruthy();
    expect(document.querySelector('a[href^="mailto:"]')).toBeNull();
  });

  it("shows look-alike, control and credential contacts as plain text", async () => {
    serve({
      operator: "mailto:a@b.co%EF%BC%8Cevil%EF%BC%A0x.yz",
      contact: "https://user:pw@example.org/",
    });
    show();
    expect(await screen.findByText(/evil/)).toBeTruthy();
    expect(document.querySelector('a[href^="mailto:"], a[href*="user"]')).toBeNull();
  });

  it("shows a mailto that cannot be decoded as plain text", async () => {
    serve({ operator: "mailto:%E0", contact: "javascript:alert(1)" });
    show();
    expect(await screen.findByText(/mailto:%E0/)).toBeTruthy();
    expect(screen.queryByRole("link", { name: /E0|alert/ })).toBeNull();
  });
});

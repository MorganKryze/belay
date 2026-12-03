import { expect, type Page, test } from "@playwright/test";
import { expectNoAxeViolations, settled } from "./axe";
import { fakeServer } from "./fake-server";

test.use({ locale: "fr-FR", timezoneId: "Europe/Paris" });

const CAPTURES = process.env.BELAY_CAPTURES;

const row = (page: Page) => page.getByRole("button", { name: "Signaler un problème" });
const sheet = (page: Page) => page.getByRole("dialog", { name: "Signaler un problème" });

async function open(page: Page, support: string | null = "mailto:aide@belay.example") {
  await fakeServer(page, { instance: { privacy: support ? { support } : {} } });
  await page.goto("/settings");
  await row(page).click();
  await expect(sheet(page)).toBeVisible();
}

test("offers GitHub, mail and cancel, with no personal data in either address", async ({
  page,
}) => {
  await open(page);
  const github = sheet(page).getByRole("link", { name: /Sur GitHub/ });
  await expect(github).toContainText("Compte GitHub nécessaire");
  await expect(github).toHaveAttribute("target", "_blank");
  await expect(github).toContainText("(nouvel onglet)");
  const issue = new URL((await github.getAttribute("href"))!);
  expect(issue.origin + issue.pathname).toBe("https://github.com/MorganKryze/belay/issues/new");
  const body = issue.searchParams.get("body")!;
  expect(issue.searchParams.get("template")).toBe("bug_report.md");
  expect(body).toContain("- Platform: web");
  for (const leak of ["ada", "127.0.0.1", "localhost", "@"])
    expect(body.toLowerCase()).not.toContain(leak);

  const mail = sheet(page).getByRole("link", { name: "Par e-mail" });
  const href = (await mail.getAttribute("href"))!;
  expect(href).toMatch(/^mailto:aide@belay\.example\?/);
  expect(decodeURIComponent(href)).toContain("web");
  expect(href.toLowerCase()).not.toContain("localhost");
  await expect(sheet(page).getByRole("button", { name: "Annuler" })).toBeFocused();
  await sheet(page).getByRole("button", { name: "Annuler" }).click();
  await expect(sheet(page)).toHaveCount(0);
});

test("opens an https support contact in a new tab", async ({ page }) => {
  await open(page, "https://aide.belay.example/contact");
  const mail = sheet(page).getByRole("link", { name: /Par e-mail|Écrire/ });
  await expect(mail).toHaveAttribute("href", "https://aide.belay.example/contact");
  await expect(mail).toHaveAttribute("target", "_blank");
});

test("hides the mail choice with a plain line when no contact exists", async ({ page }) => {
  await open(page, null);
  await expect(sheet(page).getByRole("link", { name: "Par e-mail" })).toHaveCount(0);
  await expect(sheet(page)).toContainText("Cette instance ne donne pas d’adresse e-mail.");
  await expect(sheet(page).getByRole("link", { name: /Sur GitHub/ })).toBeVisible();
});

test("shows neither the mail choice nor the missing-address line while the contacts load", async ({
  page,
}) => {
  await fakeServer(page);
  let release!: () => void;
  const gate = new Promise<void>((r) => (release = r));
  await page.route("**/api/instance", async (route) => {
    await gate;
    await route.fallback();
  });
  await page.goto("/settings");
  await row(page).click();
  await expect(sheet(page).getByRole("link", { name: /Sur GitHub/ })).toBeVisible();
  await expect(sheet(page).getByRole("link", { name: "Par e-mail" })).toHaveCount(0);
  await expect(sheet(page)).not.toContainText("ne donne pas");
  release();
  await expect(sheet(page).getByRole("link", { name: "Par e-mail" })).toHaveCount(0);
  await expect(sheet(page)).toContainText("ne donne pas d’adresse e-mail");
});

test("says the contacts could not be read, rather than that there is none", async ({ page }) => {
  await fakeServer(page);
  await page.route("**/api/instance", (route) => route.fulfill({ status: 500 }));
  await page.goto("/settings");
  await row(page).click();
  await expect(sheet(page)).toContainText("n’ont pas pu être lues");
  await expect(sheet(page)).not.toContainText("ne donne pas");
  await expect(sheet(page).getByRole("link", { name: "Par e-mail" })).toHaveCount(0);
});

test("refuses a support contact of another scheme", async ({ page }) => {
  await open(page, "javascript:alert(1)");
  await expect(sheet(page).getByRole("link", { name: "Par e-mail" })).toHaveCount(0);
});

test.describe("look", () => {
  test.use({ reducedMotion: "reduce" });
  for (const width of [390, 1280]) {
    for (const theme of ["light", "dark"] as const) {
      test(`the sheet fits and has no axe violation at ${width} px, ${theme}`, async ({ page }) => {
        await page.setViewportSize({ width, height: width === 1280 ? 800 : 844 });
        await page.addInitScript((t) => localStorage.setItem("belay.theme", t), theme);
        await open(page);
        await settled(page);
        await expectNoAxeViolations(page);
        for (const link of await sheet(page).getByRole("link").all())
          expect((await link.boundingBox())!.height).toBeGreaterThanOrEqual(44);
        expect(
          await page.evaluate(() => document.documentElement.scrollWidth <= window.innerWidth),
        ).toBe(true);
        if (CAPTURES)
          await page.screenshot({ path: `${CAPTURES}/web-04-signaler-${width}-${theme}.png` });
      });
    }
  }
});

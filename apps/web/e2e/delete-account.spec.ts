import { expect, type Page, test } from "@playwright/test";
import { sessionByCode, starterProgram } from "@belay/shared/training/program";
import { expectNoAxeViolations, settled } from "./axe";
import { ADA, fakeServer } from "./fake-server";
import { asAndroid } from "./native";

test.use({ locale: "fr-FR", timezoneId: "Europe/Paris" });

const CAPTURES = process.env.BELAY_CAPTURES;

const deleteRow = (page: Page) => page.getByRole("button", { name: "Supprimer mon compte" });
const sheet = (page: Page) => page.getByRole("dialog", { name: /^Supprimer ton compte sur / });
const FAILED = "Ton compte n’a pas pu être supprimé. Réessaie quand le serveur répond.";
const DELETED = "Ce compte a été supprimé\u202f: ses données ont été effacées de cet appareil.";

async function openSettings(page: Page) {
  const server = await fakeServer(page);
  await page.goto("/settings");
  await expect(deleteRow(page)).toBeVisible();
  return server;
}

// The names of this browser's databases: the account's is `belay.<id>`.
const databases = (page: Page) =>
  page.evaluate(async () => (await indexedDB.databases()).map((d) => d.name));

test("offers the export, then deletes and shows the signed-out home in both tabs, no database left", async ({
  page,
  context,
}) => {
  await openSettings(page);
  const other = await context.newPage();
  await fakeServer(other);
  await other.goto("/");
  await expect(other.getByRole("link", { name: "Réglages" }).first()).toBeVisible();

  await deleteRow(page).click();
  await expect(sheet(page)).toContainText(
    "Tout ce que tu as enregistré sera effacé du serveur, tout de suite et pour de bon.",
  );
  const download = page.waitForEvent("download");
  await sheet(page).getByRole("button", { name: "Exporter d’abord" }).click();
  expect((await download).suggestedFilename()).toMatch(/\.json$/);

  await deleteRow(page).click();
  await sheet(page).getByRole("button", { name: "Supprimer", exact: true }).click();
  for (const tab of [page, other]) {
    await expect(tab).toHaveURL(/\/$/);
    await expect(tab.getByRole("main").getByRole("link", { name: "Se connecter" })).toBeVisible();
    await expect(tab.getByText(DELETED)).toBeVisible();
  }
  await expect.poll(() => databases(page)).not.toContain(`belay.${ADA.id}`);
  // The second tab never opens the erased store again.
  await other.waitForTimeout(500);
  expect(await databases(other)).not.toContain(`belay.${ADA.id}`);
  expect(await page.evaluate(() => localStorage.getItem("belay.lastUser"))).toBeNull();
});

test("a failure erases nothing and says so", async ({ page }) => {
  await openSettings(page);
  await page.route("**/api/me/delete", (route) => route.fulfill({ status: 500 }));
  await deleteRow(page).click();
  await sheet(page).getByRole("button", { name: "Supprimer", exact: true }).click();
  await expect(page.getByText(FAILED)).toHaveAttribute("role", "alert");
  await expect(page).toHaveURL(/\/settings$/);
  expect(await databases(page)).toContain(`belay.${ADA.id}`);
  await expect(deleteRow(page)).toBeEnabled();
});

test("a deletion made elsewhere erases this device and says so", async ({ page }) => {
  const server = await openSettings(page);
  server.deleted = true;
  await page.goto("/");
  await expect(page.getByText(DELETED)).toBeVisible();
  await expect(page.getByRole("main").getByRole("link", { name: "Se connecter" })).toBeVisible();
  await expect.poll(() => databases(page)).not.toContain(`belay.${ADA.id}`);
});

test("an open session is finished or deleted first", async ({ page }) => {
  const at = new Date(Date.now() - 10 * 60_000).toISOString();
  await fakeServer(page, {
    changes: [
      {
        kind: "workout",
        id: "0199c3a2-0000-7000-8000-000000000001",
        field: "start",
        sessionCode: "A",
        plan: [...sessionByCode("A", starterProgram)!.slots],
        startedAt: at,
        at,
      },
    ],
  });
  await page.goto("/");
  await expect(page.getByText("En cours", { exact: false }).first()).toBeVisible();
  await page.goto("/settings");
  await deleteRow(page).click();
  const asked = page.getByRole("dialog", { name: "Termine ta séance d’abord" });
  await expect(asked).toContainText("Termine ou supprime ta séance en cours");
  await expect(asked.getByRole("button", { name: "Supprimer", exact: true })).toHaveCount(0);
});

test("on Android the export is not offered yet, and the sheet says so", async ({
  page,
  baseURL,
}) => {
  await asAndroid(page, { instance: baseURL!, token: "a".repeat(43) });
  await fakeServer(page);
  await page.goto("/settings");
  await deleteRow(page).click();
  await expect(sheet(page)).toContainText("L’export arrive avec la prochaine mise à jour Android");
  await expect(sheet(page).getByRole("button", { name: "Exporter d’abord" })).toHaveCount(0);
});

test.describe("look", () => {
  test.use({ reducedMotion: "reduce" });
  for (const theme of ["light", "dark"] as const) {
    test(`the confirmation and the failure have no axe violation, ${theme}`, async ({ page }) => {
      await page.addInitScript((t) => localStorage.setItem("belay.theme", t), theme);
      await openSettings(page);
      await page.route("**/api/me/delete", (route) => route.fulfill({ status: 500 }));
      await deleteRow(page).click();
      await settled(page);
      await expectNoAxeViolations(page);
      await sheet(page).getByRole("button", { name: "Supprimer", exact: true }).click();
      await expect(page.getByText(FAILED)).toHaveAttribute("role", "alert");
      await expectNoAxeViolations(page);
    });
  }

  for (const width of [360, 390, 1280]) {
    for (const theme of ["light", "dark"] as const) {
      test(`the confirmation fits at ${width} px, ${theme}`, async ({ page }) => {
        await page.setViewportSize({ width, height: width === 1280 ? 800 : 844 });
        await page.addInitScript((t) => localStorage.setItem("belay.theme", t), theme);
        await openSettings(page);
        await deleteRow(page).click();
        await settled(page);
        const box = await sheet(page)
          .getByRole("button", { name: "Exporter d’abord" })
          .boundingBox();
        expect(box!.height).toBeGreaterThanOrEqual(44);
        expect(
          await page.evaluate(() => document.documentElement.scrollWidth <= window.innerWidth),
        ).toBe(true);
        if (CAPTURES)
          await page.screenshot({ path: `${CAPTURES}/web-03-suppression-${width}-${theme}.png` });
      });
    }
  }
});

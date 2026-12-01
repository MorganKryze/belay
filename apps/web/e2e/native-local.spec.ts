import { API_VERSION } from "@belay/shared/sync/limits";
import { expect, type Page, type Request, test } from "@playwright/test";
import { expectNoAxeViolations } from "./axe";
import { asAndroid, INSTANCE, routeInstance } from "./native";

test.use({ locale: "fr-FR" });

// Every request that leaves the app for another machine.
function outside(page: Page): Request[] {
  const sent: Request[] = [];
  page.on("request", (r) => {
    if (/^https?:\/\/(?!localhost[:/])/.test(r.url())) sent.push(r);
  });
  return sent;
}

const local = (page: Page) => page.getByRole("button", { name: /^Utilisation locale/ });
const server = (page: Page) => page.getByRole("button", { name: /^Connecter à un serveur/ });

// A phone with no account, no instance and no local store.
async function firstLaunch(page: Page, textScale?: number) {
  await asAndroid(page, { instance: null, textScale });
  await page.goto("/");
  await expect(page.locator(".launch")).toBeHidden();
  await expect(page.getByRole("heading", { level: 1, name: "Bienvenue dans Belay" })).toBeVisible();
}

async function expectFits(page: Page) {
  expect(
    await page.evaluate(
      () => document.documentElement.scrollWidth - document.documentElement.clientWidth,
    ),
  ).toBeLessThanOrEqual(0);
}

for (const scheme of ["light", "dark"] as const) {
  for (const width of [360, 390, 1280]) {
    test(`a phone with nothing kept shows both cards, local recommended, ${width} px ${scheme}`, async ({
      page,
    }) => {
      await page.emulateMedia({ colorScheme: scheme });
      await page.setViewportSize({ width, height: 800 });
      const sent = outside(page);
      await firstLaunch(page);
      await expect(local(page)).toContainText("Recommandé");
      await expect(local(page)).toContainText("Tes données restent sur ce téléphone");
      await expect(server(page)).not.toContainText("Recommandé");
      // Local first, then the server.
      const [a, b] = [await local(page).boundingBox(), await server(page).boundingBox()];
      expect(a!.y).toBeLessThan(b!.y);
      expect(a!.height).toBeGreaterThanOrEqual(44);
      await expectFits(page);
      await expectNoAxeViolations(page);
      await page.screenshot({ path: `test-results/l2-welcome-${width}-${scheme}.png` });
      expect(sent).toHaveLength(0);
    });
  }
}

test("the largest text keeps both cards whole and on the screen", async ({ page }) => {
  await page.setViewportSize({ width: 360, height: 800 });
  await firstLaunch(page, 2);
  await expect(local(page)).toBeVisible();
  await expect(server(page)).toBeVisible();
  await expectFits(page);
  await expectNoAxeViolations(page);
  await page.screenshot({ path: "test-results/l2-welcome-largest.png", fullPage: true });
});

test("local mode works across a relaunch and sends nothing", async ({ page }) => {
  const sent = outside(page);
  await firstLaunch(page);
  await local(page).click();
  await expect(page.getByRole("button", { name: /^Pesée/ })).toBeVisible();
  expect(await page.evaluate(() => localStorage.getItem("belay.localId"))).not.toBeNull();

  await page.getByRole("button", { name: /^Pesée/ }).click();
  const sheet = page.getByRole("dialog", { name: "Pesée" });
  await sheet.getByRole("textbox", { name: "Poids" }).fill("72,4");
  await sheet.getByRole("button", { name: "Enregistrer" }).click();
  await expect(page.getByRole("button", { name: /^Pesée/ })).toContainText("72,4");

  // One set in séance A, its load and reps typed, then validated.
  await page.goto("/workout?start=A");
  const load = page.getByRole("textbox", { name: "Charge de la série 1, kg" }).first();
  await load.fill("42,5");
  await page.getByRole("textbox", { name: "Répétitions de la série 1" }).first().fill("7");
  await page.getByRole("button", { name: "Valider la série 1" }).first().click();
  await expect(page.getByRole("img", { name: "Série 1 validée" }).first()).toBeVisible();

  // A relaunch opens the same local account: the set and the weigh-in are both there.
  await page.reload();
  await expect(page.locator(".launch")).toBeHidden();
  await expect(page.getByRole("img", { name: "Série 1 validée" }).first()).toBeVisible();
  await expect(page.getByRole("textbox", { name: "Charge de la série 1, kg" }).first()).toHaveValue(
    "42,5",
  );
  await page.goto("/");
  await expect(page.locator(".launch")).toBeHidden();
  await expect(page.getByRole("button", { name: /^Pesée/ })).toContainText("72,4");
  await expect(page.getByRole("heading", { name: "Bienvenue dans Belay" })).toHaveCount(0);
  expect(sent).toHaveLength(0);
});

test("Connecter à un serveur leads to the address, and back returns to the cards", async ({
  page,
}) => {
  await firstLaunch(page);
  await server(page).click();
  await expect(page.getByRole("heading", { level: 1, name: "Ton instance" })).toBeVisible();
  expect(await page.evaluate(() => localStorage.getItem("belay.localId"))).toBeNull();
  await page.goBack();
  await expect(local(page)).toBeVisible();
  await server(page).click();
  await page.getByRole("button", { name: "Annuler" }).click();
  await expect(local(page)).toBeVisible();
});

test("a kept account opens as today", async ({ page }) => {
  await routeInstance(page, {
    "/api/instance": {
      json: { app: "belay", api: API_VERSION, origin: INSTANCE, consentVersion: 1 },
    },
    "/api/me": { status: 401 },
  });
  await asAndroid(page);
  await page.goto("/");
  await expect(page.locator(".launch")).toBeHidden();
  await expect(page.getByRole("button", { name: "Se connecter" })).toBeVisible();
  await expect(local(page)).toHaveCount(0);
});

test("the web in a browser keeps its sign-in, with no local mode", async ({ page }) => {
  await page.route("**/api/me", (route) => route.fulfill({ status: 401 }));
  await page.goto("/");
  await expect(page.locator(".launch")).toBeHidden();
  await expect(page.getByRole("heading", { level: 1, name: "Belay" })).toBeVisible();
  await expect(local(page)).toHaveCount(0);
});

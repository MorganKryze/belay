import { expect, type Page, test } from "@playwright/test";
import { expectNoAxeViolations } from "./axe";
import { fakeServer } from "./fake-server";
import { asAndroid, INSTANCE, routeInstance } from "./native";

test.use({ locale: "fr-FR" });

const PRIVACY = {
  operator: "Camille Roux",
  contact: "confidentialite@exemple.fr",
  support: "support@exemple.fr",
  location: "France, Roubaix (OVHcloud)",
  backupDays: 30,
};

const notice = (page: Page) => page.getByRole("region", { name: "Ton accord" });
const accept = (page: Page) => page.getByRole("button", { name: "J’accepte" });
const refuse = (page: Page) => page.getByRole("button", { name: "Refuser" });

// Signed out in the browser: nobody's session, the instance's settings as given.
async function signedOut(page: Page, privacy: Record<string, unknown> = PRIVACY) {
  const server = await fakeServer(page, { instance: { privacy } });
  server.session = "expired";
  const logins: string[] = [];
  await page.route("**/auth/login**", (route) => {
    logins.push(route.request().url());
    return route.fulfill({ contentType: "text/html", body: "<!doctype html><title>IdP</title>" });
  });
  await page.goto("/");
  await expect(page.locator(".launch")).toBeHidden();
  return logins;
}

test("reads the instance's operator, contacts, place and retention before any sign-in", async ({
  page,
}) => {
  const logins = await signedOut(page);
  await page.getByRole("button", { name: "Se connecter" }).click();
  await expect(notice(page)).toBeVisible();
  await expect(notice(page)).toContainText("Gérée par Camille Roux");
  await expect(notice(page)).toContainText("confidentialite@exemple.fr");
  await expect(notice(page)).toContainText("France, Roubaix (OVHcloud)");
  await expect(notice(page)).toContainText("puis 30 jours au plus dans les sauvegardes");
  await expect(notice(page).getByRole("link", { name: /Confidentialité/ })).toHaveAttribute(
    "href",
    "/privacy",
  );
  expect(logins).toHaveLength(0);
  const before = Date.now();
  await accept(page).click();
  await expect.poll(() => logins.length).toBe(1);
  const kept = await page.evaluate(() => localStorage.getItem("belay.consent"));
  const entry = (JSON.parse(kept!) as Record<string, { version: number; at: string }>)[
    new URL(page.url()).origin
  ];
  expect(entry?.version).toBe(1);
  expect(Date.parse(entry?.at ?? "")).toBeGreaterThanOrEqual(before - 1000);
});

test("Refuser goes back to the address and creates nothing", async ({ page }) => {
  const logins = await signedOut(page);
  await page.getByRole("button", { name: "Se connecter" }).click();
  await refuse(page).click();
  await expect(notice(page)).toBeHidden();
  await expect(page.getByRole("button", { name: "Se connecter" })).toBeFocused();
  expect(logins).toHaveLength(0);
  expect(await page.evaluate(() => localStorage.getItem("belay.consent"))).toBeNull();
});

test("an old account meeting 403 sees the same screen", async ({ page }) => {
  const server = await fakeServer(page, { consent: null, instance: { privacy: PRIVACY } });
  await page.goto("/");
  await expect(notice(page)).toBeVisible();
  await expect(notice(page)).toContainText("Gérée par Camille Roux");
  await accept(page).click();
  await expect(notice(page)).toBeHidden();
  await expect.poll(() => server.consent?.version).toBe(1);
});

test("a setting the operator left out reads Non renseigné…", async ({ page }) => {
  await signedOut(page, {});
  await page.getByRole("button", { name: "Se connecter" }).click();
  await expect(notice(page)).toContainText("Non renseigné par l’opérateur de cette instance.");
  await expect(notice(page)).not.toContainText("Gérée par");
});

test("the Android app asks after the address, and Refuser goes back to it", async ({ page }) => {
  await routeInstance(page, {
    "/api/instance": {
      json: { app: "belay", api: 1, origin: INSTANCE, consentVersion: 1, privacy: PRIVACY },
    },
    "/api/me": { status: 401 },
  });
  await asAndroid(page, { instance: null });
  await page.goto("/");
  const field = page.getByRole("textbox", { name: "Adresse de l’instance" });
  await field.fill("belay.test");
  await expect(field).toHaveValue("belay.test");
  await page.getByRole("button", { name: "Continuer" }).click();
  await expect(notice(page)).toContainText("belay.test");
  await refuse(page).click();
  await expect(field).toHaveValue("belay.test");
  expect(await page.evaluate(() => localStorage.getItem("belay.instance"))).toBeNull();
  await page.getByRole("button", { name: "Continuer" }).click();
  await accept(page).click();
  await expect(page.getByRole("button", { name: "Se connecter" })).toBeVisible();
});

for (const scheme of ["light", "dark"] as const) {
  for (const width of [360, 390, 1280]) {
    test(`axe violation: consent ${scheme} ${width}`, async ({ page }) => {
      await page.emulateMedia({ colorScheme: scheme });
      await page.setViewportSize({ width, height: 900 });
      await signedOut(page);
      await page.getByRole("button", { name: "Se connecter" }).click();
      await expect(notice(page)).toContainText("Camille Roux");
      await expectNoAxeViolations(page);
      for (const b of [accept(page), refuse(page)]) {
        expect((await b.boundingBox())!.height).toBeGreaterThanOrEqual(44);
      }
    });
  }
}

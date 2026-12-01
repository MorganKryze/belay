import { API_VERSION } from "@belay/shared/sync/limits";
import { expect, type Page, type Request, test } from "@playwright/test";
import { expectNoAxeViolations } from "./axe";
import { asAndroid, INSTANCE, routeInstance, savedDocuments } from "./native";

test.use({ locale: "fr-FR" });

const NOTICE =
  "Tes données restent sur ce téléphone : rien n’est envoyé. Android ne les sauvegarde pas : exporte-les pour les garder.";
const PRIVACY_MD = "https://github.com/MorganKryze/belay/blob/main/PRIVACY.md";

// Every request that leaves the app for another machine.
function outside(page: Page): Request[] {
  const sent: Request[] = [];
  page.on("request", (r) => {
    if (/^https?:\/\/(?!localhost[:/])/.test(r.url())) sent.push(r);
  });
  return sent;
}

const eraseRow = (page: Page) =>
  page.getByRole("button", { name: "Effacer les données de cet appareil" });
const welcome = (page: Page) =>
  page.getByRole("heading", { level: 1, name: "Bienvenue dans Belay" });

// A phone in local mode, from its first screen, with one weigh-in recorded.
async function inLocalMode(
  page: Page,
  textScale?: number,
  save?: "written" | "cancelled" | "failed",
) {
  await asAndroid(page, { instance: null, textScale, save });
  await page.goto("/");
  await expect(welcome(page)).toBeVisible();
  await page.getByRole("button", { name: /^Utilisation locale/ }).click();
  await expect(page.getByRole("button", { name: /^Pesée/ })).toBeVisible();
  await page.getByRole("button", { name: /^Pesée/ }).click();
  const sheet = page.getByRole("dialog", { name: "Pesée" });
  await sheet.getByRole("textbox", { name: "Poids" }).fill("72,4");
  await sheet.getByRole("button", { name: "Enregistrer" }).click();
  await expect(page.getByRole("button", { name: /^Pesée/ })).toContainText("72,4");
}

async function openSettings(page: Page) {
  await page.goto("/settings");
  await expect(page.locator(".launch")).toBeHidden();
  await expect(eraseRow(page)).toBeVisible();
}

const localDatabases = (page: Page) =>
  page.evaluate(async () =>
    (await indexedDB.databases()).map((d) => d.name).filter((n) => n?.endsWith("@local")),
  );

for (const scheme of ["light", "dark"] as const) {
  for (const width of [360, 390, 1280]) {
    test(`shows the notice and the two actions, ${width} px ${scheme}`, async ({ page }) => {
      await page.emulateMedia({ colorScheme: scheme });
      await page.setViewportSize({ width, height: 900 });
      const sent = outside(page);
      await inLocalMode(page);
      await openSettings(page);
      await expect(page.getByText("Utilisation locale", { exact: true })).toBeVisible();
      await expect(page.getByText("Sur ce téléphone, sans serveur")).toBeVisible();
      await expect(page.getByText(NOTICE)).toBeVisible();
      await expect(page.getByRole("button", { name: "Connecter à un serveur" })).toBeVisible();
      const privacy = page.getByRole("link", { name: /^Confidentialité/ });
      await expect(privacy).toHaveAttribute("href", PRIVACY_MD);
      await expect(privacy).toHaveAccessibleName(/s’ouvre dans ton navigateur/);
      await expect(privacy).not.toHaveAttribute("target", "_blank");
      // No instance's Compte: no sign-out, no account deletion.
      await expect(page.getByRole("button", { name: "Se déconnecter" })).toHaveCount(0);
      await expect(page.getByRole("button", { name: "Supprimer mon compte" })).toHaveCount(0);
      const box = await eraseRow(page).boundingBox();
      expect(box!.height).toBeGreaterThanOrEqual(44);
      expect(
        await page.evaluate(
          () => document.documentElement.scrollWidth - document.documentElement.clientWidth,
        ),
      ).toBeLessThanOrEqual(0);
      await expectNoAxeViolations(page);
      await eraseRow(page).scrollIntoViewIfNeeded();
      await page.screenshot({ path: `test-results/l3-reglages-${width}-${scheme}.png` });
      await eraseRow(page).click();
      const sheet = page.getByRole("dialog", {
        name: "Effacer toutes les données de cet appareil ?",
      });
      await expect(sheet).toContainText("Rien ne pourra être récupéré.");
      await expectNoAxeViolations(page);
      await page.screenshot({ path: `test-results/l3-erase-${width}-${scheme}.png` });
      expect(sent).toHaveLength(0);
    });
  }
}

test("the largest text keeps the local Compte whole", async ({ page }) => {
  await page.setViewportSize({ width: 360, height: 800 });
  await inLocalMode(page, 2);
  await openSettings(page);
  await expect(page.getByText(NOTICE)).toBeVisible();
  expect(
    await page.evaluate(
      () => document.documentElement.scrollWidth - document.documentElement.clientWidth,
    ),
  ).toBeLessThanOrEqual(0);
  await expectNoAxeViolations(page);
  await page.screenshot({ path: "test-results/l3-reglages-largest.png", fullPage: true });
});

test("erasing removes the database, the tools' memory and the local id, then shows the first screen", async ({
  page,
  context,
}) => {
  const sent = outside(page);
  await inLocalMode(page);
  await page.evaluate(async () => {
    localStorage.setItem("belay.tools.v1", JSON.stringify({ kept: true }));
    const cache = await caches.open("belay-media");
    await cache.put("/media/loop.mp4", new Response("loop"));
  });
  expect(await localDatabases(page)).toHaveLength(1);
  // A second tab on the same local account.
  const other = await context.newPage();
  await asAndroid(other, { instance: null });
  await other.goto("/");
  await expect(other.getByRole("button", { name: /^Pesée/ })).toContainText("72,4");

  await openSettings(page);
  await eraseRow(page).click();
  const sheet = page.getByRole("dialog", {
    name: "Effacer toutes les données de cet appareil ?",
  });
  // Two steps: the row only asks; nothing is gone yet.
  expect(await localDatabases(page)).toHaveLength(1);
  await sheet.getByRole("button", { name: "Effacer", exact: true }).click();
  await expect(welcome(page)).toBeVisible();

  expect(await localDatabases(page)).toHaveLength(0);
  expect(
    await page.evaluate(() => [
      localStorage.getItem("belay.localId"),
      localStorage.getItem("belay.tools.v1"),
      localStorage.getItem("belay.localErasing"),
    ]),
  ).toEqual([null, null, null]);
  expect(await page.evaluate(() => caches.has("belay-media"))).toBe(false);
  // The other tab never reopens it, and starts again on the first screen.
  await expect(other.getByRole("button", { name: /^Pesée/ })).toHaveCount(0);
  await other.reload();
  await expect(welcome(other)).toBeVisible();
  expect(await localDatabases(page)).toHaveLength(0);
  expect(sent).toHaveLength(0);
});

const eraseSheet = (page: Page) =>
  page.getByRole("dialog", { name: "Effacer toutes les données de cet appareil\u202f?" });

test("the erase sheet offers the export first and a saved one leaves Effacer available", async ({
  page,
}) => {
  await inLocalMode(page);
  await openSettings(page);
  await eraseRow(page).click();
  const sheet = eraseSheet(page);
  await expect(sheet.getByRole("button", { name: "Exporter d’abord" })).toBeVisible();
  await sheet.getByRole("button", { name: "Exporter d’abord" }).click();
  await expect(sheet.getByRole("status")).toContainText("Fichier enregistré");
  await expect(sheet).toBeVisible();
  const saved = await savedDocuments(page);
  expect(saved).toHaveLength(1);
  expect(JSON.parse(saved[0]!.text).format).toBe("belay-export");
  await page.screenshot({ path: "test-results/fix-erase-export-saved.png" });
  await sheet.getByRole("button", { name: "Effacer", exact: true }).click();
  await expect(welcome(page)).toBeVisible();
});

test("a cancelled export in the erase sheet says nothing was saved", async ({ page }) => {
  await inLocalMode(page, undefined, "cancelled");
  await openSettings(page);
  await eraseRow(page).click();
  const sheet = eraseSheet(page);
  await sheet.getByRole("button", { name: "Exporter d’abord" }).click();
  await expect(sheet.getByRole("status")).toHaveText("Aucun fichier enregistré.");
  await expect(sheet.getByText(/Fichier enregistré/)).toHaveCount(0);
  await expect(sheet.getByRole("button", { name: "Effacer", exact: true })).toBeVisible();
  await page.screenshot({ path: "test-results/fix-erase-export-cancelled.png" });
});

test("a failed export in the erase sheet says so", async ({ page }) => {
  await inLocalMode(page, undefined, "failed");
  await openSettings(page);
  await eraseRow(page).click();
  const sheet = eraseSheet(page);
  await sheet.getByRole("button", { name: "Exporter d’abord" }).click();
  await expect(sheet.getByRole("alert")).toHaveText(
    "Le fichier n’a pas pu être enregistré. Réessaie.",
  );
});

test("an erase that fails says it ends at the next launch, which finishes it", async ({ page }) => {
  await inLocalMode(page);
  await openSettings(page);
  await page.evaluate(() => {
    IDBFactory.prototype.deleteDatabase = () => {
      throw new DOMException("refused", "UnknownError");
    };
  });
  await eraseRow(page).click();
  await page
    .getByRole("dialog", { name: "Effacer toutes les données de cet appareil\u202f?" })
    .getByRole("button", { name: "Effacer", exact: true })
    .click();
  await expect(
    page.getByRole("alert").filter({ hasText: "L’effacement n’a pas abouti" }),
  ).toContainText("il se terminera au prochain lancement");
  // A final screen: no retry, and the app under it is no longer offered.
  await expect(page.getByRole("heading", { name: /L’effacement n’a pas abouti/ })).toBeVisible();
  await expect(eraseRow(page)).toBeHidden();
  await page.goto("/");
  await expect(welcome(page)).toBeVisible();
  expect(await localDatabases(page)).toHaveLength(0);
});

test("a refused erase after signing in from local mode never signs the relaunch in", async ({
  page,
}) => {
  const asked: string[] = [];
  await routeInstance(page, {
    "/api/instance": {
      json: { app: "belay", api: API_VERSION, origin: INSTANCE, consentVersion: 1 },
    },
    "/api/me": { json: { id: "u1", displayName: "Alex" } },
    "POST /auth/native/token": { json: { token: "t1" } },
  });
  page.on("request", (request) => {
    if (new URL(request.url()).pathname === "/api/me") asked.push(request.url());
  });
  await asAndroid(page, { instance: null, authenticate: { url: "belay://auth?code=c1" } });
  await page.goto("/");
  await page.getByRole("button", { name: /^Utilisation locale/ }).click();
  await expect(page.getByRole("button", { name: /^Pesée/ })).toBeVisible();
  await openSettings(page);
  await page.getByRole("button", { name: "Connecter à un serveur" }).click();
  await page.getByRole("textbox", { name: "Adresse de l’instance" }).fill(INSTANCE);
  await page.getByRole("button", { name: "Continuer" }).click();
  await page.getByRole("button", { name: "J’accepte" }).click();
  // Back in Réglages, the attach asks first; this instance records no consent, so nothing goes.
  await page.waitForURL((url) => url.pathname === "/settings");
  await page.getByRole("button", { name: /^(OK|Pas maintenant)$/ }).click();
  await expect(page.locator(".launch")).toBeHidden();
  await page.goto("/");
  await expect(page.getByRole("button", { name: /^Pesée/ })).toBeVisible();
  await openSettings(page);
  // Refused at this launch and at the next: the sweep cannot finish either.
  await page.addInitScript(() => {
    IDBFactory.prototype.deleteDatabase = () => {
      throw new DOMException("refused", "UnknownError");
    };
  });
  await page.evaluate(() => {
    IDBFactory.prototype.deleteDatabase = () => {
      throw new DOMException("refused", "UnknownError");
    };
  });
  await eraseRow(page).click();
  await page
    .getByRole("dialog", { name: "Effacer toutes les données de cet appareil\u202f?" })
    .getByRole("button", { name: "Effacer", exact: true })
    .click();
  await expect(page.getByRole("heading", { name: /L’effacement n’a pas abouti/ })).toBeVisible();
  asked.length = 0;
  // The relaunch: the app starts on its root.
  await page.goto("/");
  await expect(welcome(page)).toBeVisible();
  // Cleaned up already: only the old store waits, and local mode stays open.
  await expect(page.getByText(/Un effacement se termine/)).toHaveCount(0);
  await expect(page.getByRole("button", { name: /^Utilisation locale/ })).toBeEnabled();
  expect(await page.evaluate(() => localStorage.getItem("belay.instance"))).toBeNull();
  expect(await page.evaluate(() => sessionStorage.getItem("belay.fake.token"))).toBeNull();
  expect(asked).toHaveLength(0);
});

test("the erase says it is working until the delete has landed", async ({ page }) => {
  await inLocalMode(page);
  await openSettings(page);
  // A connection that ignores the delete's request holds it back, until the test lets go.
  await page.evaluate(async () => {
    const name = (await indexedDB.databases()).find((d) => d.name?.endsWith("@local"))!.name!;
    const held = await new Promise<IDBDatabase>((resolve) => {
      const open = indexedDB.open(name);
      open.onsuccess = () => resolve(open.result);
    });
    (window as unknown as { letGo: () => void }).letGo = () => held.close();
  });
  await eraseRow(page).click();
  await page
    .getByRole("dialog", { name: "Effacer toutes les données de cet appareil\u202f?" })
    .getByRole("button", { name: "Effacer", exact: true })
    .click();
  await expect(page.getByRole("status").filter({ hasText: "Effacement…" })).toBeVisible();
  await page.waitForTimeout(2000);
  await expect(page.getByRole("status").filter({ hasText: "Effacement…" })).toBeVisible();
  await expect(welcome(page)).toHaveCount(0);
  await page.evaluate(() => (window as unknown as { letGo: () => void }).letGo());
  await expect(welcome(page)).toBeVisible({ timeout: 10_000 });
});

test("an erase after signing in from local mode leaves no instance, no token, and the first screen", async ({
  page,
}) => {
  await routeInstance(page, {
    "/api/instance": {
      json: { app: "belay", api: API_VERSION, origin: INSTANCE, consentVersion: 1 },
    },
    "/api/me": { json: { id: "u1", displayName: "Alex" } },
    "POST /auth/native/token": { json: { token: "t1" } },
  });
  await asAndroid(page, { instance: null, authenticate: { url: "belay://auth?code=c1" } });
  await page.goto("/");
  await page.getByRole("button", { name: /^Utilisation locale/ }).click();
  await page.getByRole("button", { name: /^Pesée/ }).click();
  const weigh = page.getByRole("dialog", { name: "Pesée" });
  await weigh.getByRole("textbox", { name: "Poids" }).fill("72,4");
  await weigh.getByRole("button", { name: "Enregistrer" }).click();
  await expect(page.getByRole("button", { name: /^Pesée/ })).toContainText("72,4");
  await openSettings(page);
  await page.getByRole("button", { name: "Connecter à un serveur" }).click();
  await page.getByRole("textbox", { name: "Adresse de l’instance" }).fill(INSTANCE);
  await page.getByRole("button", { name: "Continuer" }).click();
  await page.getByRole("button", { name: "J’accepte" }).click();
  // The sign-in starts the app again in Réglages, where the attach asks first; this instance
  // records no consent, so nothing goes and the session ends.
  await page.waitForURL((url) => url.pathname === "/settings");
  await page.getByRole("button", { name: /^(OK|Pas maintenant)$/ }).click();
  await page.goto("/");
  await expect(page.getByRole("button", { name: /^Pesée/ })).toContainText("72,4");
  // The ended attach gave back the earlier address (none).
  expect(await page.evaluate(() => localStorage.getItem("belay.instance"))).toBeNull();
  // A token and an address as a stopped send leaves them, waiting for the resume: the store
  // stays local.
  await page.evaluate((origin) => {
    localStorage.setItem("belay.instance", origin);
    sessionStorage.setItem("belay.fake.token", JSON.stringify({ origin, token: "t1" }));
  }, INSTANCE);
  expect(await page.evaluate(() => localStorage.getItem("belay.instance"))).toBe(INSTANCE);
  await openSettings(page);
  await eraseRow(page).click();
  await page
    .getByRole("dialog", { name: "Effacer toutes les données de cet appareil\u202f?" })
    .getByRole("button", { name: "Effacer", exact: true })
    .click();
  await expect(welcome(page)).toBeVisible();
  await page.reload();
  await expect(welcome(page)).toBeVisible();
  expect(await page.evaluate(() => sessionStorage.getItem("belay.fake.token"))).toBeNull();
  expect(await page.evaluate(() => localStorage.getItem("belay.instance"))).toBeNull();
});

test("the local Health page with the import on shows no error", async ({ page }) => {
  await asAndroid(page, { instance: null, health: {} });
  await page.goto("/");
  await page.getByRole("button", { name: /^Utilisation locale/ }).click();
  await expect(page.getByRole("button", { name: /^Pesée/ })).toBeVisible();
  await page.goto("/settings/health");
  await expect(page.locator(".launch")).toBeHidden();
  const on = page.getByRole("switch").first();
  await on.click();
  await expect(on).toHaveAttribute("aria-checked", "true");
  await expect(page.getByRole("heading", { level: 1 })).toBeVisible();
  await expect(page.getByText(/Une erreur|Something went wrong|Recharger/)).toHaveCount(0);
});

test("an open séance is finished or deleted before an erase", async ({ page }) => {
  await inLocalMode(page);
  await page.goto("/workout?start=A");
  await page.getByRole("textbox", { name: "Charge de la série 1, kg" }).first().fill("40");
  await page.getByRole("textbox", { name: "Répétitions de la série 1" }).first().fill("8");
  await page.getByRole("button", { name: "Valider la série 1" }).first().click();
  await expect(page.getByRole("img", { name: "Série 1 validée" }).first()).toBeVisible();
  await openSettings(page);
  await eraseRow(page).click();
  const sheet = page.getByRole("dialog", { name: "Termine ta séance d’abord" });
  await expect(sheet).toContainText("Termine ou supprime ta séance en cours");
  await expect(sheet.getByRole("button", { name: "Effacer", exact: true })).toHaveCount(0);
  expect(await localDatabases(page)).toHaveLength(1);
});

test("Connecter à un serveur reaches the address and sends nothing", async ({ page }) => {
  const sent = outside(page);
  await inLocalMode(page);
  await openSettings(page);
  await page.getByRole("button", { name: "Connecter à un serveur" }).click();
  await expect(page.getByRole("heading", { level: 1, name: "Ton instance" })).toBeVisible();
  await page.goBack();
  await expect(eraseRow(page)).toBeVisible();
  await page.getByRole("button", { name: "Connecter à un serveur" }).click();
  await page.getByRole("button", { name: "Annuler" }).click();
  await expect(eraseRow(page)).toBeVisible();
  expect(sent).toHaveLength(0);
});

test("nothing waits to be sent while local", async ({ page, context }) => {
  await inLocalMode(page);
  await openSettings(page);
  await context.setOffline(true);
  await page.evaluate(() => window.dispatchEvent(new Event("offline")));
  await expect(
    page.getByText(/en attente|attend d’être envoyée|attendent d’être envoyées/),
  ).toHaveCount(0);
  await page.getByRole("link", { name: "Accueil" }).click();
  await expect(page.getByRole("button", { name: /^Pesée/ })).toContainText("72,4");
  await expect(
    page.getByText(/en attente|attend d’être envoyée|attendent d’être envoyées/),
  ).toHaveCount(0);
});

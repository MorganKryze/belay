import { API_VERSION } from "@belay/shared/sync/limits";
import { expect, type Page, test } from "@playwright/test";
import { expectNoAxeViolations } from "./axe";
import { fakeServer } from "./fake-server";
import { asAndroid, INSTANCE, routeInstance, sheetOpenedAt } from "./native";

test.use({ locale: "fr-FR" });

// As the server serves them: each contact an https URL or a mailto: address, as the parser reads it.
const PRIVACY = {
  operatorName: "Camille Martin",
  operator: "https://camille.exemple.fr/",
  contact: "mailto:confidentialite@exemple.fr",
  support: "mailto:support@exemple.fr",
  location: "France, Roubaix (OVHcloud)",
  backupDays: 30,
};

const notice = (page: Page) => page.getByRole("region", { name: "Ton accord" });
const accept = (page: Page) => page.getByRole("button", { name: "J’accepte" });
const refuse = (page: Page) => page.getByRole("button", { name: "Refuser" });
const heading = (page: Page) => page.getByRole("heading", { level: 1, name: "Ton accord" });

// An old account's notice, opened as the ruling has it: from the banner, the screen kept under it.
async function fromBanner(page: Page) {
  const banner = page.getByRole("status").filter({ hasText: "Ton accord manque" });
  await banner.getByRole("link", { name: "Lire la notice" }).click();
  await expect(notice(page)).toBeVisible();
}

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
  await page.getByRole("main").getByRole("link", { name: "Se connecter" }).click();
  await expect(notice(page)).toBeVisible();
  await expect(notice(page)).toContainText("Gérée par Camille Martin");
  await expect(notice(page).getByRole("link", { name: "camille.exemple.fr" })).toBeVisible();
  await expect(notice(page)).toContainText("France, Roubaix (OVHcloud)");
  // The same list as the instance's privacy page, every category of it.
  const stored = notice(page).getByRole("list", { name: "Ce qui est enregistré" });
  await expect(stored.getByRole("listitem")).toHaveCount(8);
  await expect(stored).toContainText("un identifiant et un nom affiché");
  await expect(stored).toContainText("Ton objectif de perte de poids");
  await expect(stored).toContainText("Tes notes, en texte libre");
  await expect(stored).toContainText("L’heure de ton accord");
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
  await page.getByRole("main").getByRole("link", { name: "Se connecter" }).click();
  await refuse(page).click();
  await expect(notice(page)).toBeHidden();
  await expect(page.getByRole("main").getByRole("link", { name: "Se connecter" })).toBeVisible();
  expect(logins).toHaveLength(0);
  expect(await page.evaluate(() => localStorage.getItem("belay.consent"))).toBeNull();
});

test("an old account meeting 403 sees the same screen", async ({ page }) => {
  const server = await fakeServer(page, { consent: null, instance: { privacy: PRIVACY } });
  await page.goto("/");
  await fromBanner(page);
  await expect(notice(page)).toContainText("Gérée par Camille Martin");
  await accept(page).click();
  await expect(notice(page)).toBeHidden();
  await expect.poll(() => server.consent?.version).toBe(1);
});

test("a setting the operator left out reads Non renseigné…", async ({ page }) => {
  await signedOut(page, {});
  await page.getByRole("main").getByRole("link", { name: "Se connecter" }).click();
  await expect(notice(page)).toContainText(
    "Gérée par Non renseigné par l’opérateur de cette instance.",
  );
  await expect(notice(page).getByRole("link", { name: /exemple/ })).toHaveCount(0);
});

test("the Android app asks after the address, and Refuser goes back to it", async ({ page }) => {
  await routeInstance(page, {
    "/api/instance": {
      json: {
        app: "belay",
        api: API_VERSION,
        origin: INSTANCE,
        consentVersion: 1,
        privacy: PRIVACY,
      },
    },
    "/api/me": { status: 401 },
  });
  await asAndroid(page, { instance: null });
  await page.goto("/");
  // The first screen: a server, not local mode.
  await page.getByRole("button", { name: /^Connecter à un serveur/ }).click();
  const field = page.getByRole("textbox", { name: "Adresse de l’instance" });
  await field.fill("belay.test");
  await expect(field).toHaveValue("belay.test");
  await page.getByRole("button", { name: "Continuer" }).click();
  await expect(notice(page)).toContainText("belay.test");
  // Back is the address step too.
  await page.goBack();
  await expect(field).toHaveValue("belay.test");
  await page.getByRole("button", { name: "Continuer" }).click();
  await expect(notice(page)).toContainText("belay.test");
  // A tap kept from before goes with a refusal.
  await page.evaluate((o) => {
    localStorage.setItem(
      "belay.consent",
      JSON.stringify({ [o]: { version: 1, at: "2026-11-01T00:00:00.000Z" } }),
    );
  }, INSTANCE);
  await refuse(page).click();
  await expect(field).toHaveValue("belay.test");
  expect(await page.evaluate(() => localStorage.getItem("belay.instance"))).toBeNull();
  expect(await page.evaluate(() => localStorage.getItem("belay.consent"))).toBeNull();
  await page.getByRole("button", { name: "Continuer" }).click();
  await accept(page).click();
  await expect(page.getByRole("button", { name: "Se connecter" })).toBeVisible();
});

test("the Android app's first run shows the notice once, from the address to the sheet", async ({
  page,
}) => {
  await routeInstance(page, {
    "/api/instance": {
      json: {
        app: "belay",
        api: API_VERSION,
        origin: INSTANCE,
        consentVersion: 1,
        privacy: PRIVACY,
      },
    },
    "/api/me": { status: 401 },
  });
  await asAndroid(page, { instance: null });
  await page.goto("/");
  // The first screen: a server, not local mode.
  await page.getByRole("button", { name: /^Connecter à un serveur/ }).click();
  await page.getByRole("textbox", { name: "Adresse de l’instance" }).fill("belay.test");
  await page.getByRole("button", { name: "Continuer" }).click();
  await accept(page).click();
  // The tap on the address step is the sign-in's own: the sheet opens with no second notice.
  await expect.poll(() => sheetOpenedAt(page)).toContain(`${INSTANCE}/auth/native/start`);
  await expect(heading(page)).toHaveCount(0);
  // The sheet was closed: the next sign-in is a new one, and reads the notice again.
  await page.getByRole("button", { name: "Se connecter" }).click();
  await expect(heading(page)).toBeVisible();
});

for (const scheme of ["light", "dark"] as const) {
  for (const width of [360, 390, 1280]) {
    test(`axe violation: consent ${scheme} ${width}`, async ({ page }) => {
      await page.emulateMedia({ colorScheme: scheme });
      await page.setViewportSize({ width, height: 900 });
      await signedOut(page);
      await page.getByRole("main").getByRole("link", { name: "Se connecter" }).click();
      await expect(notice(page)).toContainText("camille.exemple.fr");
      await expectNoAxeViolations(page);
      for (const b of [accept(page), refuse(page)]) {
        expect((await b.boundingBox())!.height).toBeGreaterThanOrEqual(44);
      }
    });
  }
}

for (const path of [
  "/body",
  "/workouts?tab=history",
  "/settings/profile",
  "/settings/supplements",
]) {
  test(`Se connecter on ${path} shows the notice first`, async ({ page }) => {
    const logins = await signedOut(page);
    await page.goto(path);
    await page.getByRole("main").getByRole("link", { name: "Se connecter" }).click();
    await expect(heading(page)).toBeVisible();
    expect(logins).toHaveLength(0);
    await accept(page).click();
    await expect.poll(() => logins.length).toBe(1);
    expect(new URL(logins[0]!).searchParams.get("returnTo")).toBe(
      new URL(path, "http://x").pathname,
    );
  });
}

test("the Android sign-in step shows the notice before any sign-in", async ({ page }) => {
  await routeInstance(page, {
    "/api/instance": {
      json: {
        app: "belay",
        api: API_VERSION,
        origin: INSTANCE,
        consentVersion: 1,
        privacy: PRIVACY,
      },
    },
    "/api/me": { status: 401 },
  });
  await asAndroid(page);
  await page.goto("/");
  await page.getByRole("button", { name: "Se connecter" }).click();
  await expect(heading(page)).toBeVisible();
  expect(await sheetOpenedAt(page)).toBeNull();
});

test("Refuser forgets a tap kept from before", async ({ page }) => {
  await signedOut(page);
  await page.evaluate(() =>
    localStorage.setItem(
      "belay.consent",
      JSON.stringify({ [location.origin]: { version: 1, at: "2026-11-01T00:00:00.000Z" } }),
    ),
  );
  await page.getByRole("main").getByRole("link", { name: "Se connecter" }).click();
  await refuse(page).click();
  await expect(heading(page)).toBeHidden();
  expect(await page.evaluate(() => localStorage.getItem("belay.consent"))).toBeNull();
});

test("contacts show without mailto:, as links, and never a javascript: one", async ({ page }) => {
  await signedOut(page, { ...PRIVACY, operator: "javascript:alert(1)" });
  await page.getByRole("main").getByRole("link", { name: "Se connecter" }).click();
  await expect(notice(page)).toContainText("confidentialite@exemple.fr");
  await expect(notice(page)).not.toContainText("mailto:");
  const mail = notice(page).getByRole("link", { name: "confidentialite@exemple.fr" });
  await expect(mail).toHaveAttribute("href", "mailto:confidentialite@exemple.fr");
  await expect(mail).toHaveAttribute("rel", "noopener noreferrer");
  await expect(notice(page).locator('a[href^="javascript:"]')).toHaveCount(0);
});

test("the notice opens with focus on its title, and Back returns to where it was asked", async ({
  page,
}) => {
  await signedOut(page);
  await page.getByRole("main").getByRole("link", { name: "Se connecter" }).click();
  await expect(heading(page)).toBeFocused();
  await page.goBack();
  await expect(heading(page)).toBeHidden();
  await expect(page.getByRole("main").getByRole("link", { name: "Se connecter" })).toBeVisible();
});

test("an account without consent is told on every screen and led to the notice", async ({
  page,
}) => {
  await fakeServer(page, { consent: null, instance: { privacy: PRIVACY } });
  await page.goto("/body");
  const banner = page.getByRole("status").filter({ hasText: "Ton accord manque" });
  await expect(banner).toBeVisible();
  await banner.getByRole("link", { name: "Lire la notice" }).click();
  await expect(heading(page)).toBeFocused();
});

test("an unreachable instance can be asked again", async ({ page }) => {
  await signedOut(page);
  let fail = true;
  await page.route("**/api/instance", (route) =>
    fail
      ? route.abort("internetdisconnected")
      : route.fulfill({ json: { consentVersion: 1, privacy: PRIVACY } }),
  );
  await page.getByRole("main").getByRole("link", { name: "Se connecter" }).click();
  await expect(page.getByRole("alert")).toBeVisible();
  await expect(accept(page)).toBeDisabled();
  fail = false;
  await page.getByRole("button", { name: "Réessayer" }).click();
  await expect(accept(page)).toBeEnabled();
});

test("Refuser on an old account says so when signing out fails", async ({ page }) => {
  await fakeServer(page, { consent: null, instance: { privacy: PRIVACY } });
  await page.route("**/auth/logout", (route) => route.fulfill({ status: 500 }));
  await page.goto("/");
  await fromBanner(page);
  await refuse(page).click();
  await expect(page.getByRole("alert")).toContainText("Déconnexion impossible");
});

test("J’accepte on an old account works once and shows it", async ({ page }) => {
  const server = await fakeServer(page, { consent: null, instance: { privacy: PRIVACY } });
  await page.goto("/");
  await fromBanner(page);
  await accept(page).click();
  await expect.poll(() => server.consent?.version).toBe(1);
  await expect(heading(page)).toBeHidden();
});

test("Accueil keeps its content under the banner for an account without consent", async ({
  page,
}) => {
  await fakeServer(page, { consent: null, instance: { privacy: PRIVACY } });
  await page.goto("/");
  await expect(page.getByRole("status").filter({ hasText: "Ton accord manque" })).toBeVisible();
  await expect(page.getByRole("heading", { level: 1, name: /Bonjour Ada/ })).toBeVisible();
  await expect(heading(page)).toHaveCount(0);
});

test("Refuser with a séance open asks to finish it first, and stays signed in", async ({
  page,
}) => {
  // Its sync refused, the séance is this device's own, started here.
  await fakeServer(page, { consent: null, instance: { privacy: PRIVACY } });
  const logouts: string[] = [];
  await page.route("**/auth/logout", (route) => {
    logouts.push(route.request().url());
    return route.fulfill({ json: { redirectTo: "/" } });
  });
  await page.goto("/workout?start=A");
  await expect(page.getByRole("textbox", { name: /Charge de la série 1/ }).first()).toBeVisible();
  await fromBanner(page);
  await refuse(page).click();
  const asked = page.getByRole("dialog", { name: "Termine ta séance d’abord" });
  await expect(asked).toContainText("Termine ta séance avant de te déconnecter.");
  await asked.getByRole("button", { name: "OK" }).click();
  await expect(page).toHaveURL(/\/workout$/);
  await expect(notice(page)).toBeHidden();
  expect(logouts).toEqual([]);
});

test("Confidentialité says it opens a new tab, and J’accepte is never under the tab bar", async ({
  page,
}) => {
  await page.setViewportSize({ width: 390, height: 844 });
  await signedOut(page);
  await page.getByRole("main").getByRole("link", { name: "Se connecter" }).click();
  await expect(
    notice(page).getByRole("link", { name: /Confidentialité.*nouvel onglet/ }),
  ).toBeVisible();
  await accept(page).scrollIntoViewIfNeeded();
  await accept(page).click({ trial: true, timeout: 3000 });
  await refuse(page).click({ trial: true, timeout: 3000 });
});

for (const path of ["/workouts", "/workout", "/settings", "/tools"]) {
  test(`an account without consent is told on ${path} too`, async ({ page }) => {
    await fakeServer(page, { consent: null, instance: { privacy: PRIVACY } });
    await page.goto(path);
    await expect(page.getByRole("status").filter({ hasText: "Ton accord manque" })).toBeVisible();
  });
}

test("a sign-in cancelled at the provider forgets the tap, and the next one shows the notice again", async ({
  page,
}) => {
  const logins = await signedOut(page);
  await page.getByRole("main").getByRole("link", { name: "Se connecter" }).click();
  await accept(page).click();
  await expect.poll(() => logins.length).toBe(1);
  // The provider sends the person back without a session.
  await page.goto("/?signin=denied");
  await expect(page.getByRole("alert")).toBeVisible();
  expect(await page.evaluate(() => localStorage.getItem("belay.consent"))).toBeNull();
  await page.getByRole("main").getByRole("link", { name: "Se connecter" }).click();
  await expect(notice(page)).toBeVisible();
  expect(logins).toHaveLength(1);
});

test("a refused sign-in says so on a browser that keeps an earlier account", async ({ page }) => {
  const server = await fakeServer(page);
  await page.goto("/");
  await expect(page.getByRole("heading", { level: 1, name: /Ada/ })).toBeVisible();
  // That session has ended; another person signs in here and the server refuses them.
  server.session = "expired";
  await page.goto("/?signin=denied");
  await expect(page.getByRole("alert")).toHaveText(
    "Ton compte n’a pas accès à Belay. Demande l’accès à la personne qui gère cette instance.",
  );
  await expect(page).toHaveURL((url) => url.search === "");
  await page.reload();
  await expect(page.getByRole("heading", { level: 1 })).toBeVisible();
  await expect(page.getByRole("alert")).toHaveCount(0);
});

test("signing out forgets a tap still kept", async ({ page }) => {
  await fakeServer(page);
  await page.route("**/auth/logout", (route) => route.fulfill({ json: { redirectTo: "/" } }));
  await page.goto("/settings");
  await page.evaluate(() =>
    localStorage.setItem(
      "belay.consent",
      JSON.stringify({ [location.origin]: { version: 1, at: "2026-11-01T00:00:00.000Z" } }),
    ),
  );
  await page.getByRole("button", { name: "Se déconnecter" }).click();
  await page
    .getByRole("dialog")
    .getByRole("button", { name: /Se déconnecter/ })
    .click();
  // The sign-out ends in a page load: storage is read once the home page has settled, never
  // while the old page is being torn down.
  await page.waitForURL((url) => url.pathname === "/");
  await page.waitForLoadState("load");
  await expect.poll(() => page.evaluate(() => localStorage.getItem("belay.consent"))).toBeNull();
});

for (const width of [390, 1280]) {
  test(`the notice shows alone at ${width} px, signed out or not`, async ({ page }) => {
    await page.setViewportSize({ width, height: 844 });
    await signedOut(page);
    await page.getByRole("main").getByRole("link", { name: "Se connecter" }).click();
    await expect(notice(page)).toBeVisible();
    await expect(page.getByRole("navigation")).toHaveCount(0);
    await fakeServer(page, { consent: null, instance: { privacy: PRIVACY } });
    await page.goto("/");
    await fromBanner(page);
    await expect(page.getByRole("navigation")).toHaveCount(0);
  });
}

test("the banner's Lire la notice reads as a button on its tint", async ({ page }) => {
  await page.setViewportSize({ width: 390, height: 844 });
  await fakeServer(page, { consent: null, instance: { privacy: PRIVACY } });
  await page.goto("/body");
  const banner = page.getByRole("status").filter({ hasText: "Ton accord manque" });
  const link = banner.getByRole("link", { name: "Lire la notice" });
  await expect(link).toBeVisible();
  expect(Math.round((await link.boundingBox())!.height)).toBeGreaterThanOrEqual(44);
  const fills = await link.evaluate((a) => [
    getComputedStyle(a).backgroundColor,
    getComputedStyle(a.closest(".animate-drop-in")!).backgroundColor,
  ]);
  expect(fills[0]).not.toBe(fills[1]);
  await expectNoAxeViolations(page);
});

test("Refuser with a séance open leads back to it with no browser back, then signs out once it is finished", async ({
  page,
}) => {
  await fakeServer(page, { consent: null, instance: { privacy: PRIVACY } });
  const logouts: string[] = [];
  await page.route("**/auth/logout", (route) => {
    logouts.push(route.request().url());
    return route.fulfill({ json: { redirectTo: "/" } });
  });
  await page.goto("/workout?start=A");
  const load = page.getByRole("textbox", { name: "Charge de la série 1, kg" }).first();
  await expect(load).toBeVisible();
  await fromBanner(page);
  // The notice offers its own way back, as an installed app has no browser one.
  await expect(page.getByRole("link", { name: "Retour" })).toBeVisible();
  await refuse(page).click();
  await page
    .getByRole("dialog", { name: "Termine ta séance d’abord" })
    .getByRole("button", { name: "OK" })
    .click();
  await expect(load).toBeVisible();
  expect(new URL(page.url()).pathname).toBe("/workout");
  await load.fill("60");
  await page.getByRole("textbox", { name: "Répétitions de la série 1" }).first().fill("8");
  await page.getByRole("button", { name: "Valider la série 1" }).first().click();
  await page.getByRole("button", { name: "Terminer", exact: true }).click();
  await page
    .getByRole("dialog", { name: "Terminer la séance ?" })
    .getByRole("button", { name: "Terminer et enregistrer" })
    .click();
  await fromBanner(page);
  await refuse(page).click();
  await expect.poll(() => logouts.length).toBe(1);
});

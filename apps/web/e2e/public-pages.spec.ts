import { expect, type Page, test } from "@playwright/test";
import { expectNoAxeViolations } from "./axe";
import { fakeServer } from "./fake-server";

// As the server serves them: each contact an https URL or a mailto: address.
const PRIVACY = {
  operator: "https://camille.exemple.fr/",
  contact: "mailto:confidentialite@exemple.fr",
  support: null,
  location: "France, Roubaix (OVHcloud)",
  backupDays: 30,
};
const UNSET_FR = "Non renseigné par l’opérateur de cette instance.";

// Nobody signed in, no sign-in ever asked.
async function signedOut(page: Page, path: string, privacy: Record<string, unknown> = PRIVACY) {
  const server = await fakeServer(page, { instance: { privacy } });
  server.session = "expired";
  const logins: string[] = [];
  await page.route("**/auth/login**", (route) => {
    logins.push(route.request().url());
    return route.abort();
  });
  await page.goto(path);
  await expect(page.locator(".launch")).toBeHidden();
  return { server, logins };
}

const main = (page: Page) => page.getByRole("main");

test.describe("in French", () => {
  test.use({ locale: "fr-FR" });

  test("serves both pages signed out, in French", async ({ page }) => {
    const { logins } = await signedOut(page, "/privacy");
    await expect(page.getByRole("heading", { level: 1, name: "Confidentialité" })).toBeVisible();
    await expect(main(page)).toContainText("camille.exemple.fr");
    await expect(main(page)).toContainText("confidentialite@exemple.fr");
    await expect(main(page)).not.toContainText("mailto:");
    await expect(main(page)).toContainText("France, Roubaix (OVHcloud)");
    await expect(main(page)).toContainText("aucune publicité");
    await expect(main(page)).toContainText("Retirer ton accord, c’est supprimer ton compte.");
    // The unset support says so, never an empty line.
    await expect(main(page)).toContainText(UNSET_FR);
    const mail = main(page)
      .getByRole("link", { name: /confidentialite@exemple\.fr/ })
      .first();
    await expect(mail).toHaveAttribute("href", "mailto:confidentialite@exemple.fr");
    await expect(mail).toHaveAttribute("rel", "noopener noreferrer");
    const web = main(page).getByRole("link", { name: /camille\.exemple\.fr/ });
    await expect(web).toHaveAttribute("target", "_blank");
    await expect(web).toContainText("(s’ouvre dans un nouvel onglet)");

    await page.goto("/delete-account");
    await expect(
      page.getByRole("heading", { level: 1, name: "Supprimer ton compte" }),
    ).toBeVisible();
    await expect(main(page)).toContainText("Réglages › Compte › Supprimer mon compte");
    await expect(main(page)).toContainText("Santé ou Health Connect");
    await expect(main(page)).toContainText("Les fichiers que tu as exportés");
    await expect(main(page)).toContainText("prochain contact");
    await expect(
      main(page).getByRole("link", { name: /confidentialite@exemple\.fr/ }),
    ).toBeVisible();
    expect(logins).toEqual([]);
  });

  test("lists what is stored and never the e-mail", async ({ page }) => {
    await signedOut(page, "/privacy");
    const stored = main(page).getByRole("list", { name: "Ce qui est enregistré" });
    await expect(stored).toContainText("un identifiant et un nom affiché, jamais ton e-mail");
    await expect(stored).toContainText("pesées");
    await expect(stored).toContainText("L’heure de ton accord");
  });

  test("gives backups' days, or Non renseigné", async ({ page }) => {
    await signedOut(page, "/privacy");
    await expect(main(page)).toContainText("Les sauvegardes : 30 jours.");
    await page.goto("/delete-account");
    await expect(main(page)).toContainText("30 jours au plus");

    await page.unrouteAll({ behavior: "ignoreErrors" });
    await signedOut(page, "/delete-account", {});
    await expect(main(page)).toContainText(UNSET_FR);
    await expect(main(page)).not.toContainText("30 jours");
    await page.goto("/privacy");
    await expect(main(page)).toContainText(`Les sauvegardes : ${UNSET_FR}`);
    // Every setting unset: no link, each line says so.
    await expect(main(page).getByRole("link")).toHaveCount(0);
  });

  test("a value is shown as text, never as markup or a link of another scheme", async ({
    page,
  }) => {
    await signedOut(page, "/privacy", {
      operator: "javascript:alert(1)",
      contact: "<b>x</b>",
      location: "<img src=x onerror=alert(1)>",
    });
    await expect(main(page)).toContainText("<img src=x onerror=alert(1)>");
    await expect(main(page)).toContainText("javascript:alert(1)");
    await expect(main(page).locator("img, b")).toHaveCount(0);
    await expect(main(page).getByRole("link")).toHaveCount(0);
  });

  test("an unreachable instance says so and can be asked again", async ({ page }) => {
    await fakeServer(page, {});
    await page.unroute("**/api/instance");
    let calls = 0;
    await page.route("**/api/instance", (route) =>
      ++calls === 1
        ? route.abort()
        : route.fulfill({ json: { consentVersion: 1, privacy: PRIVACY } }),
    );
    await page.goto("/privacy");
    await expect(page.getByRole("alert")).toContainText("L’instance ne répond pas");
    // The text that does not depend on the instance is still there.
    await expect(main(page)).toContainText("aucune publicité");
    await page.getByRole("button", { name: "Réessayer" }).click();
    await expect(main(page)).toContainText("France, Roubaix (OVHcloud)");
  });
});

test.describe("in English", () => {
  test.use({ locale: "en-US" });

  test("serves both pages signed out, in English", async ({ page }) => {
    await signedOut(page, "/privacy");
    await expect(page.getByRole("heading", { level: 1, name: "Privacy" })).toBeVisible();
    await expect(main(page)).toContainText("never your e-mail");
    await expect(main(page)).toContainText("Not provided by this instance’s operator.");
    await page.goto("/delete-account");
    await expect(
      page.getByRole("heading", { level: 1, name: "Delete your account" }),
    ).toBeVisible();
    await expect(main(page)).toContainText("30 days at most");
  });
});

test.describe("gates", () => {
  test.use({ locale: "fr-FR" });
  for (const path of ["/privacy", "/delete-account"]) {
    for (const scheme of ["light", "dark"] as const) {
      for (const width of [360, 390, 1280]) {
        test(`axe violation: ${path} ${scheme} ${width}`, async ({ page }) => {
          await page.emulateMedia({ colorScheme: scheme });
          await page.setViewportSize({ width, height: 900 });
          await signedOut(page, path);
          await expect(main(page)).toContainText("confidentialite@exemple.fr");
          await expectNoAxeViolations(page);
          const overflow = await page.evaluate(
            () => document.documentElement.scrollWidth - document.documentElement.clientWidth,
          );
          expect(overflow).toBeLessThanOrEqual(0);
        });
      }
    }
  }
});

test.describe("offline", () => {
  test.use({ locale: "en-US" });

  test("both pages open offline after a first visit, and say the instance is out of reach", async ({
    page,
    context,
  }) => {
    await page.route("**/api/me", (r) => r.fulfill({ status: 401 }));
    await page.goto("/");
    await page.waitForFunction(() => navigator.serviceWorker.controller !== null);
    await context.setOffline(true);
    for (const [path, title] of [
      ["/privacy", "Privacy"],
      ["/delete-account", "Delete your account"],
    ] as const) {
      await page.goto(path);
      await expect(page.getByRole("heading", { level: 1, name: title })).toBeVisible();
      await expect(page.getByRole("alert")).toBeVisible();
    }
    await expect(main(page)).toContainText("Apple Health or Health Connect");
  });
});

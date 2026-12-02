import { expect, type Page, test } from "@playwright/test";
import { expectNoAxeViolations } from "./axe";
import { fakeServer } from "./fake-server";

// As the server serves them: each contact an https URL or a mailto: address.
const PRIVACY = {
  operatorName: "Camille Roux",
  operator: "https://camille.exemple.fr/",
  contact: "mailto:confidentialite@exemple.fr",
  support: null,
  location: "France, Roubaix (OVHcloud)",
  backupDays: 30,
  sessionTtlDays: 7,
  sessionMaxDays: 21,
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
    const operator = main(page).getByRole("listitem").filter({ hasText: "Camille Roux" });
    await expect(operator).toContainText("Opérateur et responsable de tes données");
    // The sign-in's life as the instance serves it.
    await expect(main(page)).toContainText(
      "Ta connexion : 7 jours après sa dernière utilisation, 21 au plus.",
    );
    await expect(main(page)).toContainText("Réglages › Compte › Supprimer mon compte");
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
    await expect(main(page)).not.toContainText("Réglages › Supprimer mon compte");
    await expect(main(page)).toContainText("Santé ou Health Connect");
    await expect(main(page)).toContainText("Les fichiers que tu as exportés");
    // Bounded: only devices still signed in learn it.
    await expect(main(page)).toContainText(
      "Tes appareils encore connectés effacent leur copie à leur prochain contact.",
    );
    await expect(main(page)).toContainText("plus de 7 jours");
    // The instance's log line of the deletion stays, with no personal data.
    await expect(main(page)).toContainText("account deleted");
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
    await expect(stored).toContainText("année de naissance");
    await expect(stored).toContainText("taille");
    await expect(stored).toContainText("objectif");
    await expect(stored).toContainText("programmes");
    await expect(stored).toContainText("notes");
    await expect(stored).toContainText("connexions");
    await expect(stored.getByRole("listitem")).toHaveCount(8);
  });

  test("links the account deletion page", async ({ page }) => {
    await signedOut(page, "/privacy");
    await main(page).getByRole("link", { name: "Comment supprimer ton compte" }).click();
    await expect(
      page.getByRole("heading", { level: 1, name: "Supprimer ton compte" }),
    ).toBeVisible();
  });

  test("without a privacy contact, the locked-out row gives the operator, then support", async ({
    page,
  }) => {
    const locked = (p: Page) =>
      main(p).getByRole("region", { name: "Tu ne peux plus te connecter ?" });
    await signedOut(page, "/delete-account", {
      ...PRIVACY,
      contact: null,
      operator: "mailto:camille@exemple.fr",
      support: "mailto:aide@exemple.fr",
    });
    await expect(locked(page)).toContainText("camille@exemple.fr");
    await page.unrouteAll({ behavior: "ignoreErrors" });
    await signedOut(page, "/delete-account", {
      ...PRIVACY,
      contact: null,
      operator: null,
      support: "mailto:aide@exemple.fr",
    });
    await expect(locked(page)).toContainText("aide@exemple.fr");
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
    // Every setting unset: no contact link, each line says so.
    await expect(main(page).getByRole("link")).toHaveText(["Comment supprimer ton compte"]);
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
    await expect(main(page).getByRole("link")).toHaveText(["Comment supprimer ton compte"]);
  });

  test("an unreachable instance says so, again on a second failure, and can be asked again", async ({
    page,
  }) => {
    await fakeServer(page, {});
    await page.unroute("**/api/instance");
    let calls = 0;
    let release = () => {};
    await page.route("**/api/instance", async (route) => {
      calls += 1;
      if (calls <= 2) return route.abort();
      await new Promise<void>((r) => (release = r));
      return route.fulfill({ json: { consentVersion: 1, privacy: PRIVACY } });
    });
    await page.goto("/privacy");
    const alert = page.getByRole("alert");
    await expect(alert).toContainText("L’instance ne répond pas");
    // The text that does not depend on the instance is still there.
    await expect(main(page)).toContainText("aucune publicité");
    const retry = page.getByRole("button", { name: "Réessayer" });
    const first = await alert.elementHandle();
    await retry.click();
    // A second failure is a new alert, so it is announced again.
    await expect
      .poll(async () => (await alert.elementHandle())?.evaluate((e, f) => e !== f, first))
      .toBe(true);
    await expect(alert).toContainText("L’instance ne répond pas");
    await retry.click();
    await expect(retry).toHaveAttribute("aria-busy", "true");
    release();
    await expect(main(page)).toContainText("France, Roubaix (OVHcloud)");
    await expect(page.getByRole("heading", { level: 1, name: "Confidentialité" })).toBeFocused();
  });

  test("serves the join page signed out, without asking to sign in", async ({ page }) => {
    const { logins } = await signedOut(page, "/join");
    await expect(page.getByRole("heading", { level: 1, name: "Rejoindre Belay" })).toBeVisible();
    await expect(main(page)).toContainText("Cette instance est hébergée par Camille Roux.");
    await expect(main(page)).toContainText("Demande une invitation à Camille Roux.");
    await expect(main(page)).toContainText("ne les chiffre pas de bout en bout");
    await expect(main(page)).toContainText("Sauvegardes gardées 30 jours.");
    await expect(main(page)).toContainText("L’app iPhone n’est pas encore distribuée.");
    const issues = main(page).getByRole("link", { name: /Les problèmes connus sur GitHub/ });
    await expect(issues).toHaveAttribute("href", "https://github.com/MorganKryze/belay/issues");
    await main(page).getByRole("link", { name: "Confidentialité" }).click();
    await expect(page.getByRole("heading", { level: 1, name: "Confidentialité" })).toBeVisible();
    await page.goBack();
    await main(page).getByRole("link", { name: "Supprimer ton compte" }).click();
    await expect(
      page.getByRole("heading", { level: 1, name: "Supprimer ton compte" }),
    ).toBeVisible();
    expect(logins).toEqual([]);
  });

  test("join page with every setting unset", async ({ page }) => {
    const { logins } = await signedOut(page, "/join", {});
    await expect(main(page)).toContainText(`Cette instance est hébergée par\u202f: ${UNSET_FR}`);
    await expect(main(page)).toContainText(
      "Demande une invitation à la personne qui t’a envoyé ce lien.",
    );
    await expect(main(page)).toContainText(`Sauvegardes gardées\u202f: ${UNSET_FR}`);
    await expect(main(page).getByRole("link")).toHaveText([
      /Le code source de l’app Android/,
      /Confidentialité/,
      /Supprimer ton compte/,
      /Les problèmes connus sur GitHub/,
    ]);
    expect(logins).toEqual([]);
  });

  test("join page when the instance cannot be read", async ({ page }) => {
    await fakeServer(page, {});
    await page.unroute("**/api/instance");
    await page.route("**/api/instance", (route) => route.abort());
    await page.goto("/join");
    await expect(page.getByRole("alert")).toContainText("L’instance ne répond pas");
    await expect(page.getByRole("button", { name: "Réessayer" })).toBeVisible();
    await expect(main(page)).toContainText("Dans un navigateur");
    await expect(main(page)).toContainText("Signaler un problème");
    await expect(main(page).getByRole("link", { name: /GitHub/ })).toBeVisible();
    // Nothing claimed about the instance.
    await expect(main(page)).not.toContainText("hébergée par");
    await expect(main(page)).not.toContainText("Demande une invitation");
    await expect(main(page)).not.toContainText("Sauvegardes");
  });

  test("join page asks no other host", async ({ page }) => {
    const others: string[] = [];
    await page.route(
      (url) => url.hostname !== "localhost",
      (route) => {
        others.push(route.request().url());
        return route.abort();
      },
    );
    await signedOut(page, "/join");
    await expect(main(page)).toContainText("Camille Roux");
    await page.waitForLoadState("networkidle");
    expect(others).toEqual([]);
  });
});

test.describe("in English", () => {
  test.use({ locale: "en-US" });

  test("serves both pages signed out, in English", async ({ page }) => {
    await signedOut(page, "/privacy");
    await expect(page.getByRole("heading", { level: 1, name: "Privacy" })).toBeVisible();
    await expect(main(page)).toContainText("never your e-mail");
    await expect(main(page)).toContainText("Not provided by this instance’s operator.");
    await expect(main(page)).toContainText("Your sign-in: 7 days after its last use, 21 at most.");
    await page.goto("/delete-account");
    await expect(
      page.getByRole("heading", { level: 1, name: "Delete your account" }),
    ).toBeVisible();
    await expect(main(page)).toContainText("30 days at most");
  });

  test("serves the join page signed out, in English", async ({ page }) => {
    const { logins } = await signedOut(page, "/join");
    await expect(page.getByRole("heading", { level: 1, name: "Join Belay" })).toBeVisible();
    await expect(main(page)).toContainText("This instance is hosted by Camille Roux.");
    await expect(main(page)).toContainText("Backups kept 30 days.");
    expect(logins).toEqual([]);
  });
});

test.describe("gates", () => {
  test.use({ locale: "fr-FR" });
  for (const path of ["/privacy", "/delete-account", "/join"]) {
    for (const scheme of ["light", "dark"] as const) {
      for (const width of [360, 390, 1280]) {
        test(`axe violation: ${path} ${scheme} ${width}`, async ({ page }) => {
          await page.emulateMedia({ colorScheme: scheme });
          await page.setViewportSize({ width, height: 900 });
          await signedOut(page, path);
          await expect(main(page)).toContainText(
            path === "/join" ? "Camille Roux" : "confidentialite@exemple.fr",
          );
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

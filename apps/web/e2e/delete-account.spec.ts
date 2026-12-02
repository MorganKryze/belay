import { expect, type Page, test } from "@playwright/test";
import { sessionByCode, starterProgram } from "@belay/shared/training/program";
import { expectNoAxeViolations, settled } from "./axe";
import { ADA, fakeServer } from "./fake-server";
import { asAndroid, savedDocuments } from "./native";

test.use({ locale: "fr-FR", timezoneId: "Europe/Paris" });

const CAPTURES = process.env.BELAY_CAPTURES;

const deleteRow = (page: Page) => page.getByRole("button", { name: "Supprimer mon compte" });
const sheet = (page: Page) => page.getByRole("dialog", { name: /^Supprimer ton compte sur / });
const FAILED = "Ton compte n’a pas pu être supprimé. Réessaie quand le serveur répond.";
const WRONG_ACCOUNT =
  "Ton compte n’a pas été supprimé\u202f: l’instance a répondu pour un autre compte. Recharge la page.";
const DELETED = "Ce compte a été supprimé\u202f: ses données ont été effacées de cet appareil.";

async function openSettings(page: Page) {
  const server = await fakeServer(page);
  await page.goto("/settings");
  await expect(deleteRow(page)).toBeVisible();
  return server;
}

// The account is deleted from another device once this page's first sync has been answered. A
// sync still in flight would meet the 410 in the page being left, whose erase then deletes the
// store the next page has just opened: that page waits on a message sent before it listened.
async function deleteElsewhere(server: Awaited<ReturnType<typeof fakeServer>>) {
  await expect.poll(() => server.requests.length).toBeGreaterThan(0);
  server.deleted = true;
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

test("a session now another account's deletes nothing and says so", async ({ page }) => {
  const server = await openSettings(page);
  server.user = "0199c3a2-0000-7000-8000-0000000000b0";
  await deleteRow(page).click();
  await sheet(page).getByRole("button", { name: "Supprimer", exact: true }).click();
  await expect(page.getByText(WRONG_ACCOUNT)).toHaveAttribute("role", "alert");
  expect(await databases(page)).toContain(`belay.${ADA.id}`);
});

test("a 410 for the cookie's other account keeps this one and says so", async ({ page }) => {
  await openSettings(page);
  // Another tab signed this browser in as Bea, whose account is gone; this tab still shows Ada.
  await page.evaluate(() =>
    localStorage.setItem(
      "belay.lastUser",
      JSON.stringify({ id: "0199c3a2-0000-7000-8000-0000000000b0", displayName: "Bea" }),
    ),
  );
  await page.route("**/api/me/delete", (route) =>
    route.fulfill({ status: 410, json: { error: "account_deleted" } }),
  );
  await deleteRow(page).click();
  await sheet(page).getByRole("button", { name: "Supprimer", exact: true }).click();
  await expect(page.getByText(WRONG_ACCOUNT)).toHaveAttribute("role", "alert");
  expect(await databases(page)).toContain(`belay.${ADA.id}`);
});

test("a lost 204 then the server's 410 is done", async ({ page }) => {
  await openSettings(page);
  await page.route("**/api/me/delete", (route) =>
    route.fulfill({ status: 410, json: { error: "account_deleted" } }),
  );
  await deleteRow(page).click();
  await sheet(page).getByRole("button", { name: "Supprimer", exact: true }).click();
  await expect(page.getByText(DELETED)).toBeVisible();
  await expect.poll(() => databases(page)).not.toContain(`belay.${ADA.id}`);
});

for (const [name, answer] of [
  ["offline", "abort"],
  ["a proxy's 410 page", 410],
] as const) {
  test(`${name} is a failure that erases nothing`, async ({ page }) => {
    await openSettings(page);
    await page.route("**/api/me/delete", (route) =>
      answer === "abort"
        ? route.abort("internetdisconnected")
        : route.fulfill({ status: answer, contentType: "text/html", body: "<p>Gone</p>" }),
    );
    await deleteRow(page).click();
    await sheet(page).getByRole("button", { name: "Supprimer", exact: true }).click();
    await expect(page.getByText(FAILED)).toHaveAttribute("role", "alert");
    expect(await databases(page)).toContain(`belay.${ADA.id}`);
  });
}

test("while deleting, the focus is on Suppression…", async ({ page }) => {
  await openSettings(page);
  let answer!: () => void;
  await page.route("**/api/me/delete", async (route) => {
    await new Promise<void>((r) => (answer = r));
    await route.fulfill({ status: 500 });
  });
  await deleteRow(page).click();
  await sheet(page).getByRole("button", { name: "Supprimer", exact: true }).click();
  const working = page.getByRole("status").filter({ hasText: "Suppression…" });
  await expect(working).toBeFocused();
  answer();
  await expect(page.getByText(FAILED)).toBeVisible();
});

test("the Compte group names the instance and the account and links Confidentialité, the deletion a row of its own after the sign-out", async ({
  page,
}) => {
  await openSettings(page);
  const group = page.getByRole("region", { name: "Compte" });
  await expect(group).toContainText(`localhost:${process.env.E2E_PORT ?? 4173}`);
  await expect(group).toContainText("Ada");
  await expect(group.getByRole("link", { name: /Confidentialité/ })).toHaveAttribute(
    "href",
    "/privacy",
  );
  await expect(group).toContainText("Retirer ton accord, c’est supprimer ton compte.");
  // The instance row carries its server tile, as the other rows their icons.
  await expect(group.getByRole("listitem").first().locator("[data-slot=row-icon]")).toHaveCount(1);
  // The deletion is a red row of its own, after the card, its footer and the sign-out.
  await expect(group.getByRole("button", { name: "Supprimer mon compte" })).toHaveCount(0);
  const top = async (l: ReturnType<Page["getByRole"]>) => (await l.boundingBox())!.y;
  const privacy = await top(group.getByRole("link", { name: /Confidentialité/ }));
  const footer = await top(group.getByText("Retirer ton accord", { exact: false }));
  const signOut = await top(page.getByRole("button", { name: "Se déconnecter" }));
  const remove = await top(deleteRow(page));
  expect(privacy).toBeLessThan(footer);
  expect(footer).toBeLessThan(signOut);
  expect(signOut).toBeLessThan(remove);
});

test("the deleted-account line is a tinted card above Belay, the tools link on the content edge", async ({
  page,
}) => {
  await page.setViewportSize({ width: 390, height: 844 });
  const server = await openSettings(page);
  await deleteElsewhere(server);
  await page.goto("/");
  const line = page.getByText(DELETED);
  await expect(line).toBeVisible();
  const title = page.getByRole("heading", { level: 1, name: "Belay" });
  expect((await line.boundingBox())!.y).toBeLessThan((await title.boundingBox())!.y);
  // Polled: a line read while the home re-renders is detached and has no style.
  await expect(line).not.toHaveCSS("background-color", "rgba(0, 0, 0, 0)");
  const tools = page.getByRole("link", { name: "Utiliser les outils sans compte" });
  const edge = (await title.boundingBox())!.x;
  expect(Math.abs((await tools.boundingBox())!.x - edge)).toBeLessThanOrEqual(1);
});

test("the sheet names the backups even when their length is unknown", async ({ page }) => {
  await openSettings(page);
  await deleteRow(page).click();
  await expect(sheet(page)).toContainText(
    "les sauvegardes de l’instance, jusqu’à ce qu’elles expirent, gardent leur copie",
  );
});

test("a history that cannot be read still opens the sheet", async ({ page }) => {
  await page.addInitScript(() => {
    const getAll = IDBObjectStore.prototype.getAll;
    IDBObjectStore.prototype.getAll = function (...args) {
      if (this.name === "workouts") throw new DOMException("refused", "UnknownError");
      return getAll.apply(this, args);
    };
  });
  await openSettings(page);
  await deleteRow(page).click();
  await expect(sheet(page)).toBeVisible();
});

test("a deletion made elsewhere erases this device and says so", async ({ page }) => {
  const server = await openSettings(page);
  await deleteElsewhere(server);
  await page.goto("/");
  await expect(page.getByText(DELETED)).toBeVisible();
  await expect(page.getByRole("main").getByRole("link", { name: "Se connecter" })).toBeVisible();
  await expect.poll(() => databases(page)).not.toContain(`belay.${ADA.id}`);
});

test("a page that missed the erase message still lands on the first screen and says so", async ({
  page,
  context,
}) => {
  const server = await openSettings(page);
  // This page hears no message, as one that opened the store after it went out.
  const other = await context.newPage();
  await other.addInitScript(() => {
    Reflect.deleteProperty(window, "BroadcastChannel");
  });
  await fakeServer(other);
  await other.goto("/");
  await expect(other.getByRole("link", { name: "Réglages" }).first()).toBeVisible();

  await deleteElsewhere(server);
  await page.goto("/");
  await expect(page.getByText(DELETED)).toBeVisible();
  await expect(other.getByText(DELETED)).toBeVisible();
  await expect(other.getByRole("main").getByRole("link", { name: "Se connecter" })).toBeVisible();
  // The erased store is never opened again.
  await other.waitForTimeout(500);
  expect(await databases(other)).not.toContain(`belay.${ADA.id}`);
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

test("on Android the sheet offers the export through the save picker", async ({
  page,
  baseURL,
}) => {
  await asAndroid(page, { instance: baseURL!, token: "a".repeat(43) });
  await fakeServer(page);
  await page.goto("/settings");
  await deleteRow(page).click();
  await expect(sheet(page)).toContainText("Exporte d’abord tes données pour les garder");
  await sheet(page).getByRole("button", { name: "Exporter d’abord" }).click();
  await expect.poll(async () => (await savedDocuments(page)).length).toBe(1);
  expect(JSON.parse((await savedDocuments(page))[0]!.text).app.platform).toBe("android");
});

test("on Android a picker closed from the sheet says nothing was saved", async ({
  page,
  baseURL,
}) => {
  await asAndroid(page, { instance: baseURL!, token: "a".repeat(43), save: "cancelled" });
  await fakeServer(page);
  await page.goto("/settings");
  await deleteRow(page).click();
  await sheet(page).getByRole("button", { name: "Exporter d’abord" }).click();
  await expect(page.getByText("Aucun fichier enregistré.")).toHaveAttribute("role", "status");
});

for (const how of ["here", "elsewhere"] as const) {
  test(`on Android a deletion made ${how} lands on the first screen, says so and offers local mode`, async ({
    page,
    baseURL,
  }) => {
    await asAndroid(page, { instance: baseURL!, token: "a".repeat(43) });
    const server = await fakeServer(page);
    await page.goto("/settings");
    await expect(deleteRow(page)).toBeVisible();
    if (how === "here") {
      await deleteRow(page).click();
      await sheet(page).getByRole("button", { name: "Supprimer", exact: true }).click();
    } else {
      await deleteElsewhere(server);
      await page.goto("/");
    }
    await expect(page.getByText(DELETED)).toBeVisible();
    await expect(page.getByRole("heading", { name: /^Bienvenue/ })).toBeVisible();
    await expect(page.getByRole("button", { name: "Se connecter" })).toHaveCount(0);
    await page.getByRole("button", { name: /^Utilisation locale/ }).click();
    await expect(page.getByRole("button", { name: /^Pesée/ })).toBeVisible();
    expect(await page.evaluate(() => localStorage.getItem("belay.instance"))).toBeNull();
  });
}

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

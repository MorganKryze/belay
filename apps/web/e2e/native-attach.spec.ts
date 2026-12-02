import { expect, type Page, test } from "@playwright/test";
import type { SyncRequest } from "@belay/shared/sync/schema";
import { expectNoAxeViolations } from "./axe";
import { fakeServer, refuseChanges } from "./fake-server";
import { asAndroid } from "./native";

test.use({ locale: "fr-FR" });

const TOKEN = "tok-attach";
const preview = (page: Page) =>
  page.getByRole("heading", { level: 1, name: "Envoyer tes données vers belay.test ?" });

// Every POST to /api/sync, with the time it left and how many changes it carried.
function syncSpy(page: Page) {
  const sent: { at: number; changes: number; body: SyncRequest }[] = [];
  page.on("request", (r) => {
    if (r.method() !== "POST" || !r.url().endsWith("/api/sync")) return;
    const body = r.postDataJSON() as SyncRequest;
    sent.push({ at: Date.now(), changes: body.changes.length, body });
  });
  return sent;
}

const today = () => {
  const d = new Date();
  return `${d.getFullYear()}-${String(d.getMonth() + 1).padStart(2, "0")}-${String(d.getDate()).padStart(2, "0")}`;
};

// A phone in local mode with one weigh-in, an instance whose account holds another one that day,
// and a sign-in sheet that comes back with a code the instance exchanges for a token.
async function localPhone(page: Page, textScale?: number) {
  await asAndroid(page, {
    instance: null,
    authenticate: { url: "belay://auth?code=c1" },
    ...(textScale !== undefined && { textScale }),
  });
  // Written on the account an hour ago: the phone's weigh-in, just made, is the later one at
  // any time of day.
  const anHourAgo = new Date(Date.now() - 3_600_000).toISOString();
  const server = await fakeServer(page, {
    rows: [{ date: today(), weightKg: 80, at: anHourAgo }],
  });
  await page.route("**/auth/native/token", (route) => route.fulfill({ json: { token: TOKEN } }));
  await page.goto("/");
  await page.getByRole("button", { name: /^Utilisation locale/ }).click();
  await page.getByRole("button", { name: /^Pesée/ }).click();
  const sheet = page.getByRole("dialog", { name: "Pesée" });
  await sheet.getByRole("textbox", { name: "Poids" }).fill("72,4");
  await sheet.getByRole("button", { name: "Enregistrer" }).click();
  await expect(sheet).toBeHidden();
  await expect(page.getByRole("button", { name: /^Pesée/ })).toContainText("72,4");
  return server;
}

// Réglages › « Connecter à un serveur », the address, the notice, the sheet.
async function connect(page: Page) {
  await page.goto("/settings");
  await page.getByRole("button", { name: "Connecter à un serveur" }).click();
  await page.getByRole("textbox", { name: "Adresse de l’instance" }).fill("belay.test");
  await page.getByRole("button", { name: "Continuer" }).click();
  await page.getByRole("button", { name: "J’accepte" }).click();
}

const stillLocal = async (page: Page) => {
  await page.goto("/settings");
  await expect(page.getByText("Utilisation locale", { exact: true })).toBeVisible();
};

test("counts what goes and what overlaps, then sends each session once", async ({ page }) => {
  const sent = syncSpy(page);
  const server = await localPhone(page);
  await connect(page);
  await expect(preview(page)).toBeVisible();
  const mine = page.getByRole("list", { name: "Part de ce téléphone" });
  await expect(mine.getByRole("listitem").filter({ hasText: "Pesées" })).toHaveText("Pesées1");
  await expect(mine.getByRole("listitem").filter({ hasText: "Séances" })).toHaveText("Séances0");
  const theirs = page.getByRole("list", { name: "Déjà sur ton compte" });
  await expect(theirs.getByRole("listitem").filter({ hasText: "Pesées" })).toHaveText("Pesées1");
  await expect(page.getByText("Rien ne sera en double.")).toBeVisible();
  await page.getByRole("button", { name: /^1 valeur existe des deux côtés/ }).click();
  const both = page.getByRole("list", { name: "Des deux côtés" });
  await expect(both).toContainText(/Pesée du/);
  await expect(both).toContainText(/Gardé.: 72,4 kg, de ce téléphone/);
  await expect(both).toContainText(/Remplacé.: 80 kg, de ton compte/);
  // Signed in, consent recorded, the account pulled: still nothing of this phone has left.
  expect(sent.length).toBeGreaterThan(0);
  expect(sent.filter((s) => s.changes > 0)).toEqual([]);
  const tapped = Date.now();
  await page.getByRole("button", { name: "Envoyer", exact: true }).click();
  await expect(
    page.getByRole("heading", { name: "Tes données sont sur belay.test" }),
  ).toBeVisible();
  const carrying = sent.filter((s) => s.changes > 0);
  expect(carrying.every((s) => s.at >= tapped)).toBe(true);
  const weights = carrying.flatMap((s) => s.body.changes.filter((c) => c.kind === "weight"));
  expect(weights).toHaveLength(1);
  expect(server.rows.get(today())?.weightKg).toBe(72.4);
  await page.getByRole("button", { name: "Continuer" }).click();
  await page.goto("/settings");
  await expect(page.getByRole("button", { name: "Se déconnecter" })).toBeVisible();
  await expect(page.getByText("Tes données sont sur belay.test")).toHaveCount(0);
  expect(await page.evaluate(() => localStorage.getItem("belay.localId"))).toBeNull();
});

test("a page on the local store goes on to the account once another page's attach erases it", async ({
  page,
  context,
}) => {
  await localPhone(page);
  const localId = await page.evaluate(() => localStorage.getItem("belay.localId"));
  // A second page on the same local store, its home open.
  const other = await context.newPage();
  await asAndroid(other, { instance: null });
  await fakeServer(other);
  await other.goto("/");
  await expect(other.getByRole("button", { name: /^Pesée/ })).toContainText("72,4");

  await connect(page);
  await page.getByRole("button", { name: "Envoyer", exact: true }).click();
  await expect(
    page.getByRole("heading", { name: "Tes données sont sur belay.test" }),
  ).toBeVisible();
  // The other page holds the account now, with the weigh-in the attach sent, never a loader.
  await expect(other.getByRole("button", { name: /^Pesée/ })).toContainText("72,4");
  await other.goto("/settings");
  await expect(other.getByText("Utilisation locale", { exact: true })).toHaveCount(0);
  // The local store is never opened again.
  await other.waitForTimeout(500);
  const names = await other.evaluate(async () => (await indexedDB.databases()).map((d) => d.name));
  expect(names.some((n) => n?.includes(localId!))).toBe(false);
});

test("Pas maintenant ends the session and stays local", async ({ page }) => {
  const sent = syncSpy(page);
  let logouts = 0;
  await localPhone(page);
  await page.route("**/auth/logout", (route) => {
    if (route.request().method() === "POST") logouts++;
    return route.fulfill({ json: { redirectTo: "https://idp.example/logout" } });
  });
  await connect(page);
  await expect(preview(page)).toBeVisible();
  await page.getByRole("button", { name: "Pas maintenant" }).click();
  await expect(preview(page)).toHaveCount(0);
  expect(sent.filter((s) => s.changes > 0)).toEqual([]);
  expect(await page.evaluate(() => localStorage.getItem("belay.attach"))).toBeNull();
  expect(await page.evaluate(() => sessionStorage.getItem("belay.fake.token"))).toBeNull();
  expect(logouts).toBe(1);
  expect(await page.evaluate(() => localStorage.getItem("belay.instance"))).toBeNull();
  await stillLocal(page);
  expect(logouts).toBe(1);
  await page.goto("/");
  await expect(page.getByRole("button", { name: /^Pesée/ })).toContainText("72,4");
});

test("an open session says Termine ta séance before the address", async ({ page }) => {
  const sent = syncSpy(page);
  await localPhone(page);
  await page.goto("/workout?start=A");
  await expect(page).toHaveURL(/\/workout$/);
  await page.goto("/settings");
  await page.getByRole("button", { name: "Connecter à un serveur" }).click();
  await expect(page.getByText("Termine ta séance d’abord")).toBeVisible();
  await expect(page.getByRole("textbox", { name: "Adresse de l’instance" })).toHaveCount(0);
  expect(sent.filter((s) => s.changes > 0)).toEqual([]);
});

test("a stopped send says it resumes at the next launch", async ({ page }) => {
  const server = await localPhone(page);
  await connect(page);
  await expect(preview(page)).toBeVisible();
  server.offline = true;
  await page.getByRole("button", { name: "Envoyer", exact: true }).click();
  await expect(page.getByRole("heading", { name: "Envoi interrompu" })).toBeVisible();
  await expect(page.getByText(/La suite part dès la prochaine ouverture/)).toBeVisible();
  server.offline = false;
  await page.getByRole("button", { name: "Réessayer maintenant" }).click();
  await expect(
    page.getByRole("heading", { name: "Tes données sont sur belay.test" }),
  ).toBeVisible();
});

test("a resume held by an instance on contract version 1 says the instance needs updating", async ({
  page,
}) => {
  const server = await localPhone(page);
  await connect(page);
  await expect(preview(page)).toBeVisible();
  server.offline = true;
  await page.getByRole("button", { name: "Envoyer", exact: true }).click();
  await expect(page.getByRole("heading", { name: "Envoi interrompu" })).toBeVisible();
  server.offline = false;
  const synced = syncSpy(page);
  await page.route("**/api/instance", (route) => route.fulfill({ json: { api: 1 } }));
  // The next launch: the resume asks the version, sends nothing and says who must update.
  await page.goto("/settings");
  await expect(page.getByText(/Ton instance doit être mise à jour/)).toBeVisible();
  expect(synced).toEqual([]);
});

test("while sending, the window keeps the focus and counts the changes", async ({ page }) => {
  await localPhone(page);
  await connect(page);
  await expect(preview(page)).toBeVisible();
  let release!: () => void;
  const held = new Promise<void>((r) => (release = r));
  await page.route("**/api/sync", async (route) => {
    const body = route.request().postDataJSON() as SyncRequest;
    if (body.changes.length > 0) await held;
    return route.fallback();
  });
  await page.getByRole("button", { name: "Envoyer", exact: true }).click();
  const dialog = page.getByRole("dialog", { name: "Envoi vers belay.test" });
  await expect(dialog.getByRole("status")).toContainText(/^0 sur \d+/);
  await page.screenshot({ path: "test-results/l5-sending-390-light.png" });
  for (let i = 0; i < 6; i++) {
    await page.keyboard.press("Tab");
    expect(
      await page.evaluate(
        () =>
          !!document.activeElement?.closest("[aria-modal='true']") ||
          document.activeElement === document.body,
      ),
    ).toBe(true);
  }
  expect(await page.evaluate(() => document.getElementById("root")?.hasAttribute("inert"))).toBe(
    true,
  );
  release();
  await expect(
    page.getByRole("heading", { name: "Tes données sont sur belay.test" }),
  ).toBeVisible();
});

test("refused entries stay on this phone or are abandoned after a confirm", async ({ page }) => {
  await localPhone(page);
  await connect(page);
  await expect(preview(page)).toBeVisible();
  await refuseChanges(page);
  await page.getByRole("button", { name: "Envoyer", exact: true }).click();
  await expect(
    page.getByRole("heading", { name: "Le serveur a refusé ces saisies" }),
  ).toBeVisible();
  const refused = page.getByRole("list", { name: "Le serveur a refusé ces saisies" });
  await expect(refused).toContainText("Pesée du");
  await expect(refused).not.toContainText(today());
  await expectNoAxeViolations(page);
  await page.screenshot({ path: "test-results/l5-refused-390-light.png" });
  await page.getByRole("button", { name: "Les garder sur ce téléphone" }).click();
  await expect(page.getByText(/^Elles restent sur ce téléphone/)).toBeVisible();
  await page.getByRole("button", { name: "OK" }).click();
  await stillLocal(page);
});

test("abandoning refused entries asks first, then finishes the send", async ({ page }) => {
  await localPhone(page);
  await connect(page);
  await expect(preview(page)).toBeVisible();
  await refuseChanges(page);
  await page.getByRole("button", { name: "Envoyer", exact: true }).click();
  await page.getByRole("button", { name: "Abandonner ces saisies" }).click();
  const sheet = page.getByRole("dialog", { name: /^Abandonner ces saisies/ });
  await expect(sheet).toBeVisible();
  // The first tap only asks: still refused, still local.
  expect(await page.evaluate(() => localStorage.getItem("belay.localId"))).not.toBeNull();
  await sheet.getByRole("button", { name: "Abandonner", exact: true }).click();
  await expect(
    page.getByRole("heading", { name: "Tes données sont sur belay.test" }),
  ).toBeVisible();
  expect(await page.evaluate(() => localStorage.getItem("belay.localId"))).toBeNull();
});

test("at 360 px with the largest text the refused buttons wrap and the abandon sheet fits", async ({
  page,
}) => {
  await page.setViewportSize({ width: 360, height: 800 });
  await localPhone(page, 2);
  await connect(page);
  await expect(preview(page)).toBeVisible();
  await refuseChanges(page);
  await page.getByRole("button", { name: "Envoyer", exact: true }).click();
  const dialog = page.getByRole("dialog", { name: "Le serveur a refusé ces saisies" });
  await expect(dialog).toBeVisible();
  const handle = await dialog.elementHandle();
  const fits = () => handle!.evaluate((el) => el.scrollWidth <= el.clientWidth);
  expect(await fits()).toBe(true);
  for (const name of ["Les garder sur ce téléphone", "Abandonner ces saisies"]) {
    const button = page.getByRole("button", { name });
    await button.scrollIntoViewIfNeeded();
    const box = (await button.boundingBox())!;
    expect(box.x).toBeGreaterThanOrEqual(0);
    expect(box.x + box.width).toBeLessThanOrEqual(360);
    expect(await button.evaluate((el) => el.scrollWidth <= el.clientWidth)).toBe(true);
  }
  await page.screenshot({ path: "test-results/fix-refused-360-largest.png" });
  await page.getByRole("button", { name: "Abandonner ces saisies" }).click();
  const sheet = page.getByRole("dialog", { name: /^Abandonner ces saisies/ });
  await expect(sheet).toBeVisible();
  expect(await fits()).toBe(true);
  expect(await sheet.evaluate((el) => el.scrollWidth <= el.clientWidth)).toBe(true);
  await page.screenshot({ path: "test-results/fix-abandon-360-largest.png" });
});

for (const scheme of ["light", "dark"] as const) {
  for (const width of [360, 390, 1280]) {
    for (const textScale of [undefined, 2]) {
      test(`the preview passes the gates, ${width} px ${scheme}${textScale ? " largest text" : ""}`, async ({
        page,
      }) => {
        await page.emulateMedia({ colorScheme: scheme });
        await page.setViewportSize({ width, height: 900 });
        await localPhone(page, textScale);
        await connect(page);
        await expect(preview(page)).toBeVisible();
        await page.getByRole("button", { name: /^1 valeur existe/ }).click();
        for (const name of ["Envoyer", "Pas maintenant", /^1 valeur existe/]) {
          const button = page.getByRole("button", { name, exact: typeof name === "string" });
          await button.scrollIntoViewIfNeeded();
          await expect(button).toBeInViewport();
          expect((await button.boundingBox())!.height).toBeGreaterThanOrEqual(44);
        }
        expect(
          await page.evaluate(
            () => document.documentElement.scrollWidth - document.documentElement.clientWidth,
          ),
        ).toBeLessThanOrEqual(0);
        await expectNoAxeViolations(page);
        if (!textScale)
          await page.screenshot({ path: `test-results/l5-preview-${width}-${scheme}.png` });
      });
    }
  }
}

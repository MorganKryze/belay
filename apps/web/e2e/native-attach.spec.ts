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
  const server = await fakeServer(page, { rows: [{ date: today(), weightKg: 80 }] });
  await page.route("**/auth/native/token", (route) => route.fulfill({ json: { token: TOKEN } }));
  await page.goto("/");
  await page.getByRole("button", { name: /^Utilisation locale/ }).click();
  await page.getByRole("button", { name: /^Pesée/ }).click();
  const sheet = page.getByRole("dialog", { name: "Pesée" });
  await sheet.getByRole("textbox", { name: "Poids" }).fill("72,4");
  await sheet.getByRole("button", { name: "Enregistrer" }).click();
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
  await expect(page.getByText("1 pesée", { exact: true })).toBeVisible();
  await expect(page.getByText("0 séance", { exact: true })).toBeVisible();
  const overlaps = page.getByText("1 valeur existe des deux côtés : la plus récente est gardée.");
  await expect(overlaps).toBeVisible();
  await page.getByRole("button", { name: "Voir les valeurs" }).click();
  await expect(page.getByText(/Pesée.*: celle de ce téléphone/)).toBeVisible();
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

test("Pas maintenant ends the session and stays local", async ({ page }) => {
  const sent = syncSpy(page);
  await localPhone(page);
  await connect(page);
  await expect(preview(page)).toBeVisible();
  await page.getByRole("button", { name: "Pas maintenant" }).click();
  await expect(preview(page)).toHaveCount(0);
  expect(sent.filter((s) => s.changes > 0)).toEqual([]);
  expect(await page.evaluate(() => localStorage.getItem("belay.attach"))).toBeNull();
  expect(await page.evaluate(() => sessionStorage.getItem("belay.fake.token"))).toBeNull();
  await stillLocal(page);
  await page.goto("/");
  await expect(page.getByRole("button", { name: /^Pesée/ })).toContainText("72,4");
});

test("an open session says Termine ta séance and sends nothing", async ({ page }) => {
  const sent = syncSpy(page);
  await localPhone(page);
  await page.goto("/workout?start=A");
  await expect(page).toHaveURL(/\/workout$/);
  await connect(page);
  await expect(
    page.getByRole("heading", { name: "Termine ta séance avant de connecter un serveur." }),
  ).toBeVisible();
  await expect(preview(page)).toHaveCount(0);
  expect(sent.filter((s) => s.changes > 0)).toEqual([]);
  await page.getByRole("button", { name: "OK" }).click();
  await stillLocal(page);
});

test("a stopped send says it resumes at the next launch", async ({ page }) => {
  const server = await localPhone(page);
  await connect(page);
  await expect(preview(page)).toBeVisible();
  server.offline = true;
  await page.getByRole("button", { name: "Envoyer", exact: true }).click();
  await expect(page.getByText("L’envoi reprendra à la prochaine ouverture.")).toBeVisible();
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
  await expect(page.getByText(`Pesée, ${today()}`)).toBeVisible();
  await expectNoAxeViolations(page);
  await page.screenshot({ path: "test-results/l5-refused-390-light.png" });
  await page.getByRole("button", { name: "Les garder sur ce téléphone" }).click();
  await expect(page.getByText(/^L’export de tes données arrive/)).toBeVisible();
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
  const sheet = page.getByRole("dialog", { name: "Abandonner ces saisies ?" });
  await expect(sheet).toBeVisible();
  // The first tap only asks: still refused, still local.
  expect(await page.evaluate(() => localStorage.getItem("belay.localId"))).not.toBeNull();
  await sheet.getByRole("button", { name: "Abandonner", exact: true }).click();
  await expect(
    page.getByRole("heading", { name: "Tes données sont sur belay.test" }),
  ).toBeVisible();
  expect(await page.evaluate(() => localStorage.getItem("belay.localId"))).toBeNull();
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
        await page.getByRole("button", { name: "Voir les valeurs" }).click();
        for (const name of ["Envoyer", "Pas maintenant", "Masquer les valeurs"]) {
          const button = page.getByRole("button", { name, exact: true });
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

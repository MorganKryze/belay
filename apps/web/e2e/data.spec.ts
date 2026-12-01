import { readFile } from "node:fs/promises";
import type { Change } from "@belay/shared/sync/schema";
import { sessionByCode, starterProgram } from "@belay/shared/training/program";
import { type Browser, expect, type Page, test } from "@playwright/test";
import { expectNoAxeViolations } from "./axe";
import { fakeServer, refuseChanges } from "./fake-server";
import { asAndroid } from "./native";

// Signed in as Ada, in French, on 26 November 2026.
test.use({ locale: "fr-FR", timezoneId: "Europe/Paris" });
const NOW = new Date("2026-11-26T10:00:00+01:00");

const weight = (date: string, weightKg: number, at: string): Change => ({
  kind: "weight",
  date,
  weightKg,
  at,
});
const MINE = [
  weight("2026-11-20", 80.4, "2026-11-20T07:01:00.000Z"),
  weight("2026-11-21", 80.1, "2026-11-21T07:01:00.000Z"),
];

const exportRow = (page: Page) => page.getByRole("button", { name: /^Exporter mes données/ });
const importRow = (page: Page) => page.getByRole("button", { name: /^Importer tes données/ });

async function openSettings(page: Page, options: Parameters<typeof fakeServer>[1] = {}) {
  await page.clock.setFixedTime(NOW);
  const server = await fakeServer(page, options);
  await page.goto("/settings");
  await expect(exportRow(page)).toBeVisible();
  return server;
}

async function exportText(page: Page): Promise<{ name: string; text: string }> {
  const download = page.waitForEvent("download");
  await exportRow(page).click();
  const file = await download;
  return { name: file.suggestedFilename(), text: await readFile((await file.path())!, "utf8") };
}

// A file written by Ada's other device, which holds the two weigh-ins.
async function adasFile(browser: Browser): Promise<string> {
  const context = await browser.newContext({ locale: "fr-FR", timezoneId: "Europe/Paris" });
  const page = await context.newPage();
  await openSettings(page, { changes: MINE });
  await expect(page.getByText(/même hors ligne/)).toBeVisible();
  const { text } = await exportText(page);
  await context.close();
  return text;
}

async function choose(page: Page, text: string) {
  const chooser = page.waitForEvent("filechooser");
  await importRow(page).click();
  await (
    await chooser
  ).setFiles({
    name: "donnees",
    mimeType: "application/octet-stream",
    buffer: Buffer.from(text),
  });
}

test("downloads one file named Belay — tes données — 26 nov. 2026.json, offline too", async ({
  page,
  context,
}) => {
  const server = await openSettings(page, { changes: MINE });
  await expect(page.getByText(/même hors ligne/)).toBeVisible();
  server.offline = true;
  await context.setOffline(true);
  const { name, text } = await exportText(page);
  expect(name).toBe("Belay — tes données — 26 nov. 2026.json");
  const file = JSON.parse(text) as { rows: { weights: { date: string }[] } };
  expect(file.rows.weights.map((w) => w.date).sort()).toEqual(["2026-11-20", "2026-11-21"]);
  await expect(
    page.getByText("Fichier téléchargé\u202f: Belay — tes données — 26 nov. 2026", { exact: true }),
  ).toBeVisible();
});

test("the file and the page carry the time of the last complete sync, not the export's", async ({
  page,
  context,
}) => {
  const server = await openSettings(page, { changes: MINE });
  await expect(page.getByText(/synchronisé à 10 h 00/)).toBeVisible();
  await page.clock.setFixedTime(new Date("2026-11-26T12:00:00+01:00"));
  server.offline = true;
  await context.setOffline(true);
  await expect(page.getByText(/synchronisé à 10 h 00/)).toBeVisible();
  const { text } = await exportText(page);
  expect(JSON.parse(text)).toMatchObject({
    lastSync: NOW.toISOString(),
    exportedAt: "2026-11-26T11:00:00.000Z",
  });
});

test("in the Android app, the export is offered and never named a download", async ({
  page,
  baseURL,
}) => {
  await asAndroid(page, { instance: baseURL!, token: "a".repeat(43) });
  await page.clock.setFixedTime(NOW);
  await fakeServer(page, { changes: MINE });
  await page.goto("/settings");
  await expect(importRow(page)).toBeVisible();
  await expect(exportRow(page)).toBeVisible();
  await expect(page.getByText(/prochaine mise à jour/)).toHaveCount(0);
  await exportRow(page).click();
  await expect(page.getByText(/^Fichier enregistré/)).toBeVisible();
  await expect(page.getByText(/téléchargements|téléchargé/)).toHaveCount(0);
});

test("says what this device knew and offers to sync first when changes wait", async ({ page }) => {
  await page.clock.setFixedTime(NOW);
  await fakeServer(page, { changes: MINE });
  // No sync lands: the device holds nothing complete yet.
  const fail = (route: import("@playwright/test").Route) => route.abort("internetdisconnected");
  await page.route("**/api/sync", fail);
  await page.goto("/settings");
  await expect(
    page.getByText("Ce fichier contient ce que cet appareil connaît au 26 novembre 2026."),
  ).toBeVisible();
  const syncFirst = page.getByRole("button", { name: /^Synchroniser d’abord/ });
  await expect(syncFirst).toBeVisible();

  await page.unroute("**/api/sync", fail);
  await syncFirst.click();
  await expect(page.getByText(/même hors ligne/)).toBeVisible();
  await expect(syncFirst).toHaveCount(0);
  await expect(page.getByText("Synchronisation terminée.")).toBeVisible();
  await expect(exportRow(page)).toBeFocused();
});

test("previews counts and overlaps, then imports once; a second import changes nothing", async ({
  page,
  browser,
}) => {
  const text = await adasFile(browser);
  // This device holds an older weigh-in of the 20th.
  await openSettings(page, { changes: [weight("2026-11-20", 81, "2026-11-20T06:00:00.000Z")] });
  await expect(page.getByText(/même hors ligne/)).toBeVisible();

  await choose(page, text);
  const sheet = page.getByRole("dialog", { name: "Importer ces données ?" });
  await expect(sheet).toBeVisible();
  await expect(sheet.getByRole("heading", { name: "Importer ces données ?" })).toBeFocused();
  await expect(sheet.getByRole("listitem").filter({ hasText: "Pesées" })).toHaveText(
    "Pesées21 déjà ici",
  );
  await expect(
    sheet.getByText("1 valeur existe des deux côtés : la plus récente est gardée."),
  ).toBeVisible();
  await sheet.getByRole("button", { name: "Importer", exact: true }).click();
  await expect(sheet).toHaveCount(0);
  await expect(page.getByText("2 saisies importées.")).toBeFocused();

  // Said before anything is confirmed: there is nothing to confirm.
  await choose(page, text);
  await expect(sheet.getByText(/Ce que cet appareil a déjà reste tel quel/)).toBeVisible();
  await expect(
    sheet.getByText("Rien de nouveau\u202f: cet appareil a déjà tout ce fichier."),
  ).toBeVisible();
  await expect(sheet.getByRole("button", { name: "Importer", exact: true })).toHaveCount(0);
});

test("an effort the account holds leaves in the file and comes back once", async ({
  page,
  browser,
}) => {
  const W = "0199c3a2-7b1e-7cc0-8f3e-2d4b5a6c7d90";
  const session: Change[] = [
    {
      kind: "workout",
      id: W,
      field: "start",
      sessionCode: "A",
      plan: [...sessionByCode("A", starterProgram)!.slots],
      startedAt: "2026-11-24T17:00:00.000Z",
      at: "2026-11-24T17:00:00.000Z",
    },
    {
      kind: "workout",
      id: W,
      field: "ended",
      value: "2026-11-24T18:00:00.000Z",
      at: "2026-11-24T18:00:00.000Z",
    },
    { kind: "workout", id: W, field: "effort", value: 4, at: "2026-11-24T18:05:00.000Z" },
  ];
  const context = await browser.newContext({ locale: "fr-FR", timezoneId: "Europe/Paris" });
  const other = await context.newPage();
  await openSettings(other, { changes: session });
  await expect(other.getByText(/même hors ligne/)).toBeVisible();
  const { text } = await exportText(other);
  await context.close();
  const file = JSON.parse(text) as { rows: { workouts: Record<string, unknown>[] } };
  expect(file.rows.workouts).toEqual([
    expect.objectContaining({ id: W, effort: 4, effortAt: "2026-11-24T18:05:00.000Z" }),
  ]);
  expect(file.rows).not.toHaveProperty("efforts");

  const server = await openSettings(page);
  await expect(page.getByText(/même hors ligne/)).toBeVisible();
  const efforts = () =>
    server.requests
      .flatMap((r) => r.changes)
      .filter((c) => c.kind === "workout" && c.field === "effort");
  await choose(page, text);
  await page.getByRole("button", { name: "Importer", exact: true }).click();
  await expect(page.getByText(/^À jour/)).toBeVisible();
  await expect.poll(efforts).toEqual([session[2]]);

  await choose(page, text);
  await expect(
    page.getByText("Rien de nouveau\u202f: cet appareil a déjà tout ce fichier."),
  ).toBeVisible();
  expect(efforts()).toHaveLength(1);
});

test("a file holding only efforts is importable, and says the efforts, not an entry", async ({
  page,
  browser,
}) => {
  const W = "0199c3a2-7b1e-7cc0-8f3e-2d4b5a6c7d91";
  const plan = [...sessionByCode("A", starterProgram)!.slots];
  const held: Change[] = [
    {
      kind: "workout",
      id: W,
      field: "start",
      sessionCode: "A",
      plan,
      startedAt: "2026-11-24T17:00:00.000Z",
      at: "2026-11-24T17:00:00.000Z",
    },
    {
      kind: "workout",
      id: W,
      field: "ended",
      value: "2026-11-24T18:00:00.000Z",
      at: "2026-11-24T18:00:00.000Z",
    },
  ];
  const withEffort: Change = {
    kind: "workout",
    id: W,
    field: "effort",
    value: 4,
    at: "2026-11-24T18:05:00.000Z",
  };
  const context = await browser.newContext({ locale: "fr-FR", timezoneId: "Europe/Paris" });
  const other = await context.newPage();
  await openSettings(other, { changes: [...held, withEffort] });
  await expect(other.getByText(/même hors ligne/)).toBeVisible();
  const { text } = await exportText(other);
  await context.close();

  await openSettings(page, { changes: held });
  await expect(page.getByText(/même hors ligne/)).toBeVisible();
  await choose(page, text);
  const sheet = page.getByRole("dialog", { name: "Importer ces données ?" });
  await expect(sheet.getByText("L’effort de 1 séance arrive avec ce fichier.")).toBeVisible();
  await expect(sheet.getByText(/^Rien de nouveau/)).toHaveCount(0);
  await sheet.getByRole("button", { name: "Importer", exact: true }).click();
  await expect(page.getByText("1 effort importé.")).toBeFocused();
  await expect(page.getByText(/saisie/)).toHaveCount(0);

  await choose(page, text);
  await expect(
    page.getByText("Rien de nouveau\u202f: cet appareil a déjà tout ce fichier."),
  ).toBeVisible();
});

// The file of an account deleted since: its ids are free again on the instance.
async function otherAccountsFile(browser: Browser): Promise<string> {
  const file = JSON.parse(await adasFile(browser)) as { source: { account: string } };
  file.source.account = "0199c3a2-0000-7000-8000-0000000000ff";
  return JSON.stringify(file);
}
const OTHER_ACCOUNT =
  "Ce fichier vient d’un autre compte de cette instance\u202f: ses séances y sont encore et seront refusées ici.";

test("another account's file, once that account is deleted, imports and syncs fully", async ({
  page,
  browser,
}) => {
  const text = await otherAccountsFile(browser);
  const server = await openSettings(page);
  await expect(page.getByText(/même hors ligne/)).toBeVisible();
  await choose(page, text);
  await expect(page.getByText(OTHER_ACCOUNT)).toBeVisible();
  await page.getByRole("button", { name: "Importer", exact: true }).click();
  await expect(page.getByText("2 saisies importées.")).toBeFocused();
  await expect(page.getByText(/^À jour/)).toBeVisible();
  expect(server.requests.flatMap((r) => r.changes).filter((c) => c.kind === "weight")).toHaveLength(
    2,
  );
  await expect(page.getByRole("heading", { name: "Saisies refusées" })).toHaveCount(0);
});

test("another account's file, while that account lives, shows what the server refused", async ({
  page,
  browser,
}) => {
  const text = await otherAccountsFile(browser);
  await openSettings(page);
  await expect(page.getByText(/même hors ligne/)).toBeVisible();
  // The instance still holds those ids for their owner: it answers each change as unknown.
  await refuseChanges(page, "unknown");
  await choose(page, text);
  await page.getByRole("button", { name: "Importer", exact: true }).click();
  await expect(page.getByText("2 saisies importées.")).toBeFocused();
  const refused = page.getByRole("region", { name: "Saisies refusées" });
  await expect(refused.getByText(/^Pesée du/)).toHaveCount(2);
});

test("names the first refused row and writes nothing", async ({ page, browser }) => {
  const file = JSON.parse(await adasFile(browser)) as {
    rows: { weights: { date: string; weightKg: number }[] };
  };
  for (const w of file.rows.weights) if (w.date === "2026-11-20") w.weightKg = 512;
  const server = await openSettings(page);
  await expect(page.getByText(/même hors ligne/)).toBeVisible();
  await choose(page, JSON.stringify(file));
  const alert = page.getByRole("dialog").getByRole("alert");
  await expect(alert).toHaveText(
    "Le fichier contient une pesée du 20 novembre 2026 que Belay refuse : rien n’a été importé.",
  );
  await expect(page.getByRole("button", { name: "Importer", exact: true })).toHaveCount(0);
  // Another pick opens its own sheet, its heading focused.
  const chooser = page.waitForEvent("filechooser");
  await page.getByRole("button", { name: "Choisir un autre fichier" }).click();
  await (await chooser).setFiles({ name: "x", mimeType: "text/plain", buffer: Buffer.from("x") });
  await expect(page.getByRole("dialog").getByRole("alert")).toHaveText(
    "Ce fichier ne contient pas de données Belay.",
  );
  await expect(page.getByRole("heading", { name: "Importer ces données ?" })).toBeFocused();
  await page.keyboard.press("Escape");
  expect(server.requests.flatMap((r) => r.changes)).toEqual([]);
});

test("each unreadable file gets its own sentence", async ({ page, browser }) => {
  const good = JSON.parse(await adasFile(browser)) as Record<string, unknown>;
  await openSettings(page);
  for (const [text, said] of [
    ['{"hello":"world"}', "Ce fichier ne contient pas de données Belay."],
    ["une liste de courses", "Ce fichier ne contient pas de données Belay."],
    [
      JSON.stringify({ ...good, version: 99 }),
      "Ce fichier vient d’une version plus récente de Belay : mets l’app à jour.",
    ],
    [
      JSON.stringify(good).slice(0, 80),
      "Ce fichier est abîmé : il ne se lit pas en entier. Rien n’a été importé.",
    ],
  ] as const) {
    await choose(page, text);
    await expect(page.getByRole("dialog").getByRole("alert")).toHaveText(said);
    await page.keyboard.press("Escape");
    await expect(page.getByRole("dialog")).toHaveCount(0);
  }
});

test("no screen names a file format", async ({ page, browser }) => {
  const text = await adasFile(browser);
  await openSettings(page);
  await expect(page.getByText(/json|csv/i)).toHaveCount(0);
  await choose(page, text);
  await expect(page.getByRole("dialog")).toBeVisible();
  await expect(page.getByText(/json|csv/i)).toHaveCount(0);
});

test.describe("accessibility", () => {
  test.use({ reducedMotion: "reduce" });
  for (const width of [360, 390, 1280]) {
    for (const theme of ["light", "dark"] as const) {
      test(`Données and the import preview have no axe violation, ${width} px, ${theme}`, async ({
        page,
        browser,
      }) => {
        const text = await adasFile(browser);
        await page.setViewportSize({ width, height: 844 });
        await page.addInitScript((t) => localStorage.setItem("belay.theme", t), theme);
        await openSettings(page);
        await expectNoAxeViolations(page);
        await choose(page, text);
        await expect(page.getByRole("dialog")).toBeVisible();
        await expectNoAxeViolations(page);
      });
    }
  }
});

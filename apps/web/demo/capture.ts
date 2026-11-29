// The web app's pictures for the README's « Also on the web » block, from the built app and the
// demo account in ./data.ts, behind the e2e suite's fake server: no instance, no network, no
// real person. `pnpm demo:capture` from the repository root; the files land in docs/media/, then
// demo/compose.mjs draws the hero and the social preview from them and the iPhone's pictures.
//
// Stills are taken with reduced motion, so no shot catches a transition halfway; the clip is
// recorded with motion on and slowed to a reading pace, then turned into GIF and MP4 by ffmpeg.
import {
  expect,
  test,
  type Browser,
  type BrowserContextOptions,
  type Page,
} from "@playwright/test";
import { execFileSync } from "node:child_process";
import { mkdirSync, mkdtempSync, readdirSync, rmSync, statSync } from "node:fs";
import { tmpdir } from "node:os";
import { join } from "node:path";
import { fileURLToPath } from "node:url";
import { fakeServer } from "../e2e/fake-server";
import { DEMO_PERSON, demoChanges, NOW, weighIns } from "./data";

const OUT = fileURLToPath(new URL("../../../docs/media/", import.meta.url));
mkdirSync(OUT, { recursive: true });

type Theme = "light" | "dark";
const PHONE: BrowserContextOptions = {
  viewport: { width: 390, height: 844 },
  deviceScaleFactor: 2,
  isMobile: true,
  hasTouch: true,
};
const DESKTOP: BrowserContextOptions = {
  viewport: { width: 1440, height: 900 },
  deviceScaleFactor: 1.5,
};

test.describe.configure({ mode: "serial" });

async function open(
  browser: Browser,
  form: BrowserContextOptions,
  theme: Theme,
  { running = false, today = true, motion = false, video = "" } = {},
) {
  const context = await browser.newContext({
    ...form,
    baseURL: test.info().project.use.baseURL,
    locale: "en-US",
    timezoneId: "Europe/Paris",
    colorScheme: theme,
    reducedMotion: motion ? "no-preference" : "reduce",
    ...(video && { recordVideo: { dir: video, size: { width: 390 * 2, height: 844 * 2 } } }),
  });
  const page = await context.newPage();
  await page.addInitScript((t) => localStorage.setItem("belay.theme", t), theme);
  // A clip needs time to run (the rest timer counts down); a still stands on the clock.
  if (motion) await page.clock.install({ time: NOW });
  else await page.clock.setFixedTime(NOW);
  const server = await fakeServer(page, {
    rows: weighIns({ today }),
    changes: demoChanges({ running }),
  });
  // Registered last, so it answers first: the demo account instead of the e2e one.
  await page.route("**/api/me", (route) => route.fulfill({ json: DEMO_PERSON }));
  return { context, page, server };
}

async function drawn(page: Page) {
  await expect(page.locator(".launch")).toBeHidden();
  await expect(page.locator("main h1").first()).toBeVisible();
  await page.evaluate(() => document.fonts.ready);
  await page.waitForLoadState("networkidle");
  await page.waitForTimeout(400);
}

async function shot(page: Page, name: string) {
  await page.screenshot({ path: join(OUT, `${name}.png`), animations: "disabled", caret: "hide" });
}

for (const theme of ["light", "dark"] as const) {
  test(`desktop, ${theme}`, async ({ browser }) => {
    const { context, page } = await open(browser, DESKTOP, theme);
    for (const [path, name] of [
      ["/", "home"],
      ["/body", "body"],
      ["/workouts/program", "program"],
    ] as const) {
      await page.goto(path);
      await drawn(page);
      await shot(page, `web-${name}-${theme}`);
    }
    await context.close();
  });
}

// Records `steps` on a phone in light, then writes `<name>.mp4` and `<name>.gif`.
async function clip(
  browser: Browser,
  name: string,
  options: { running?: boolean; today?: boolean },
  steps: (page: Page) => Promise<void>,
) {
  const dir = mkdtempSync(join(tmpdir(), "belay-demo-"));
  const { context, page } = await open(browser, PHONE, "light", {
    ...options,
    motion: true,
    video: dir,
  });
  await steps(page);
  await context.close();
  const webm = join(
    dir,
    readdirSync(dir).find((f) => f.endsWith(".webm"))!,
  );
  // The first frames are the blank page before the app draws: cut them.
  const trim = ["-ss", "1.2"];
  const ffmpeg = (...args: string[]) => execFileSync("ffmpeg", ["-y", "-v", "error", ...args]);
  ffmpeg(
    ...trim,
    "-i",
    webm,
    "-vf",
    "scale=390:-2,fps=24",
    "-c:v",
    "libx264",
    "-preset",
    "slow",
    "-crf",
    "26",
    "-pix_fmt",
    "yuv420p",
    "-movflags",
    "+faststart",
    "-an",
    join(OUT, `${name}.mp4`),
  );
  const palette = join(dir, "palette.png");
  const scale = "fps=10,scale=320:-1:flags=lanczos";
  ffmpeg(...trim, "-i", webm, "-vf", `${scale},palettegen=stats_mode=diff`, palette);
  ffmpeg(
    ...trim,
    "-i",
    webm,
    "-i",
    palette,
    "-lavfi",
    `${scale}[x];[x][1:v]paletteuse=dither=bayer:bayer_scale=4:diff_mode=rectangle`,
    join(OUT, `${name}.gif`),
  );
  rmSync(dir, { recursive: true, force: true });
}

test("clip: a weigh-in, then the trend", async ({ browser }) => {
  await clip(browser, "web-clip", { today: false }, async (page) => {
    await page.goto("/");
    await drawn(page);
    await page.waitForTimeout(1500);
    await page.getByRole("button", { name: /^Weigh-in/ }).click();
    const sheet = page.getByRole("dialog", { name: "Weigh-in" });
    const weight = sheet.getByRole("textbox", { name: "Weight" });
    await weight.click();
    await weight.fill("");
    await weight.pressSequentially("80.4", { delay: 180 });
    await page.waitForTimeout(700);
    await sheet.getByRole("button", { name: "Save" }).click();
    await page.waitForTimeout(1600);
    await page
      .getByRole("navigation", { name: "Main" })
      .getByRole("link", { name: "Body" })
      .click();
    await drawn(page);
    await page.waitForTimeout(2500);
    await page.mouse.wheel(0, 500);
    await page.waitForTimeout(2200);
  });
});

test.afterAll(() => {
  for (const file of readdirSync(OUT)
    .filter((f) => f.startsWith("web-"))
    .sort())
    console.log(`${(statSync(join(OUT, file)).size / 1024).toFixed(0).padStart(6)} KB  ${file}`);
});

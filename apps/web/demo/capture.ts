// Regenerates every picture and clip the README shows, from the built web app and the demo
// account in ./data.ts, behind the e2e suite's fake server: no instance, no network, no real
// person. `pnpm demo:capture` from the repository root; the files land in docs/media/.
//
// Stills are taken with reduced motion, so no shot catches a transition halfway; the clips are
// recorded with motion on and slowed to a reading pace, then turned into GIF and MP4 by ffmpeg.
import {
  expect,
  test,
  type Browser,
  type BrowserContextOptions,
  type Page,
} from "@playwright/test";
import { execFileSync } from "node:child_process";
import { mkdirSync, mkdtempSync, readdirSync, readFileSync, rmSync, statSync } from "node:fs";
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

// The most recent finished session: the summary shows it.
function lastFinished(server: Awaited<ReturnType<typeof fakeServer>>) {
  const done = [...server.other]
    .filter(([key, row]) => key.startsWith("workouts|") && row.endedAt)
    .map(([, row]) => row as unknown as { id: string; startedAt: string });
  return done.sort((a, b) => b.startedAt.localeCompare(a.startedAt))[0]!.id;
}

const sessionBar = (page: Page) =>
  page.getByRole("region", { name: "Session in progress" }).getByRole("link");

for (const theme of ["light", "dark"] as const) {
  test(`phone, ${theme}`, async ({ browser }) => {
    const { context, page, server } = await open(browser, PHONE, theme);
    await page.goto("/");
    await drawn(page);
    await shot(page, `phone-home-${theme}`);
    await page.goto("/workouts");
    await drawn(page);
    await shot(page, `phone-sessions-${theme}`);
    await page.goto(`/workout/summary/${lastFinished(server)}`);
    await drawn(page);
    await shot(page, `phone-summary-${theme}`);
    await page.goto("/body");
    await drawn(page);
    await shot(page, `phone-body-${theme}`);
    await page.goto("/tools");
    await drawn(page);
    await shot(page, `phone-tools-${theme}`);
    await context.close();

    const live = await open(browser, PHONE, theme, { running: true });
    await live.page.goto("/");
    await drawn(live.page);
    await sessionBar(live.page).click();
    await expect(live.page.getByRole("button", { name: "Minimize the session" })).toBeVisible();
    await drawn(live.page);
    await shot(live.page, `phone-session-${theme}`);
    await live.context.close();
  });

  test(`desktop, ${theme}`, async ({ browser }) => {
    const { context, page } = await open(browser, DESKTOP, theme);
    for (const [path, name] of [
      ["/", "home"],
      ["/body", "body"],
      ["/workouts/program", "program"],
    ] as const) {
      await page.goto(path);
      await drawn(page);
      await shot(page, `desktop-${name}-${theme}`);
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
  await clip(browser, "clip-weigh-in", { today: false }, async (page) => {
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

test("clip: a set on the gym floor", async ({ browser }) => {
  await clip(browser, "clip-session", { running: true }, async (page) => {
    await page.goto("/");
    await drawn(page);
    await page.waitForTimeout(1200);
    await sessionBar(page).click();
    await expect(page.getByRole("button", { name: "Minimize the session" })).toBeVisible();
    await page.waitForTimeout(1800);
    const log = page.getByRole("button", { name: /^Log set \d+$/ }).first();
    await log.click();
    // The rest timer counts down on its own.
    await page.waitForTimeout(4500);
    const skip = page.getByRole("button", { name: "Skip" });
    if (await skip.isVisible()) await skip.click();
    await page.waitForTimeout(1800);
  });
});

// The README's hero and the social preview, composed from the stills above: a computer window
// with a phone in front of it, drawn in the app's own ground colour.
test("compose the hero and the social preview", async ({ browser }) => {
  const data = (file: string) =>
    `data:image/png;base64,${readFileSync(join(OUT, file)).toString("base64")}`;
  const context = await browser.newContext({
    viewport: { width: 1200, height: 680 },
    deviceScaleFactor: 1.5,
  });
  const page = await context.newPage();
  for (const theme of ["light", "dark"] as const) {
    const ground = theme === "light" ? "#ecebe7" : "#111214";
    const frame = theme === "light" ? "#ffffff" : "#1d1f22";
    await page.setContent(`<!doctype html><style>
      body { margin: 0; width: 1200px; height: 680px; background: ${ground}; overflow: hidden; }
      .window { position: absolute; left: 40px; top: 48px; width: 930px; border-radius: 14px;
        background: ${frame}; box-shadow: 0 24px 60px rgb(0 0 0 / .18); overflow: hidden; }
      .bar { height: 28px; display: flex; gap: 7px; align-items: center; padding-left: 14px; }
      .bar i { width: 11px; height: 11px; border-radius: 50%; background: #c9c7c1; }
      .window img { display: block; width: 100%; }
      .phone { position: absolute; right: 40px; top: 40px; width: 278px; padding: 9px;
        border-radius: 46px; background: #0b0b0c; box-shadow: 0 30px 70px rgb(0 0 0 / .3); }
      .phone img { display: block; width: 100%; border-radius: 38px; }
    </style>
    <div class="window"><div class="bar"><i></i><i></i><i></i></div>
      <img src="${data(`desktop-home-${theme}.png`)}"></div>
    <div class="phone"><img src="${data(`phone-session-${theme}.png`)}"></div>`);
    await page.evaluate(() => Promise.all([...document.images].map((i) => i.decode())));
    await page.screenshot({ path: join(OUT, `hero-${theme}.png`) });
  }

  await page.setViewportSize({ width: 1280, height: 640 });
  await page.setContent(`<!doctype html><style>
    body { margin: 0; width: 1280px; height: 640px; background: #ecebe7; overflow: hidden;
      font-family: -apple-system, "Segoe UI", system-ui, sans-serif; color: #1b1c1e; }
    .text { position: absolute; left: 84px; top: 170px; width: 620px; }
    h1 { font-size: 104px; margin: 0; letter-spacing: -3px; }
    p { font-size: 34px; line-height: 1.3; margin: 18px 0 0; color: #45474b; }
    small { display: block; margin-top: 34px; font-size: 22px; color: #6a6c70; }
    .phones { position: absolute; right: 60px; top: 60px; display: flex; gap: 22px; }
    .phones img { width: 230px; border-radius: 30px; border: 7px solid #0b0b0c; }
    .phones img + img { margin-top: 70px; }
  </style>
  <div class="text"><h1>Belay</h1>
    <p>Self-hosted strength training, private by default.</p>
    <small>Web · Android · iPhone · Apple Watch</small></div>
  <div class="phones"><img src="${data("phone-home-light.png")}"><img src="${data("phone-session-dark.png")}"></div>`);
  await page.evaluate(() => Promise.all([...document.images].map((i) => i.decode())));
  await page.screenshot({ path: join(OUT, "social-preview.png") });
  await context.close();

  for (const file of readdirSync(OUT)
    .filter((f) => /\.(png|gif|mp4)$/.test(f))
    .sort())
    console.log(`${(statSync(join(OUT, file)).size / 1024).toFixed(0).padStart(6)} KB  ${file}`);
});

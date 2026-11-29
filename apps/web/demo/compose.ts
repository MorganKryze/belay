// The README's hero and the repository's social preview, composed from the captures already in
// docs/media/: the iPhone in front, the web app behind it. Both capture scripts end with it; run
// it alone with `pnpm exec tsx apps/web/demo/compose.ts` from the repository root. The phone's outline is drawn here in CSS.
import { chromium } from "@playwright/test";
import { existsSync, readFileSync } from "node:fs";
import { join } from "node:path";
import { fileURLToPath } from "node:url";

const OUT = fileURLToPath(new URL("../../../docs/media/", import.meta.url));
const need = (file: string) => {
  if (!existsSync(join(OUT, file))) {
    // The web capture runs without Xcode: it leaves the hero as it was until both sets exist.
    console.warn(
      `docs/media/${file} is missing: the hero needs pnpm demo:capture and demo:capture:ios`,
    );
    process.exit(0);
  }
  return `data:image/png;base64,${readFileSync(join(OUT, file)).toString("base64")}`;
};

// An iPhone outline: a dark bezel, rounded as the screen is, and the island over the status bar.
const phone = (src: string, width: number) => `
  <div class="phone" style="width:${width}px">
    <img src="${src}"><i class="island"></i>
  </div>`;
const PHONE_CSS = `
  .phone { position: relative; padding: ${10}px; border-radius: 58px; background: #0b0b0c;
    box-shadow: 0 0 0 1.5px #3a3b3e, 0 30px 70px rgb(0 0 0 / .32); }
  .phone img { display: block; width: 100%; border-radius: 48px; }
  .phone .island { position: absolute; top: 21px; left: 50%; width: 31%; height: 26px;
    transform: translateX(-50%); border-radius: 13px; background: #000; }`;

const browser = await chromium.launch();
const page = await browser.newPage({
  viewport: { width: 1200, height: 700 },
  deviceScaleFactor: 1.5,
});
const shoot = async (html: { css: string; body: string }, file: string) => {
  await page.setContent(`<!doctype html><style>${PHONE_CSS}${html.css}</style>${html.body}`);
  await page.evaluate(() => Promise.all([...document.images].map((i) => i.decode())));
  await page.screenshot({ path: join(OUT, file) });
  console.log(`  ${file}`);
};

for (const theme of ["light", "dark"] as const) {
  const ground = theme === "light" ? "#ecebe7" : "#111214";
  const frame = theme === "light" ? "#ffffff" : "#1d1f22";
  await shoot(
    {
      css: `
        body { margin: 0; width: 1200px; height: 700px; background: ${ground}; overflow: hidden; }
        .window { position: absolute; left: 430px; top: 110px; width: 730px; border-radius: 14px;
          background: ${frame}; box-shadow: 0 24px 60px rgb(0 0 0 / .16); overflow: hidden; }
        .bar { height: 26px; display: flex; gap: 7px; align-items: center; padding-left: 14px; }
        .bar i { width: 10px; height: 10px; border-radius: 50%; background: #c9c7c1; }
        .window img { display: block; width: 100%; }
        .a { position: absolute; left: 60px; top: 34px; }
        .b { position: absolute; left: 330px; top: 74px; }`,
      body: `
        <div class="window"><div class="bar"><i></i><i></i><i></i></div>
          <img src="${need(`web-home-${theme}.png`)}"></div>
        <div class="a">${phone(need(`iphone-home-${theme}.png`), 290)}</div>
        <div class="b">${phone(need(`iphone-session-${theme}.png`), 270)}</div>`,
    },
    `hero-${theme}.png`,
  );
}

await page.setViewportSize({ width: 1280, height: 640 });
await shoot(
  {
    css: `
      body { margin: 0; width: 1280px; height: 640px; background: #ecebe7; overflow: hidden;
        font-family: -apple-system, "Segoe UI", system-ui, sans-serif; color: #1b1c1e; }
      .text { position: absolute; left: 80px; top: 180px; width: 600px; }
      h1 { font-size: 104px; margin: 0; letter-spacing: -3px; }
      p { font-size: 34px; line-height: 1.3; margin: 18px 0 0; color: #45474b; }
      small { display: block; margin-top: 34px; font-size: 22px; color: #6a6c70; }
      .a { position: absolute; left: 700px; top: 56px; }
      .b { position: absolute; left: 960px; top: 120px; }`,
    body: `
      <div class="text"><h1>Belay</h1>
        <p>Self-hosted strength training, private by default.</p>
        <small>iPhone and Apple Watch · web · Android</small></div>
      <div class="a">${phone(need("iphone-home-light.png"), 240)}</div>
      <div class="b">${phone(need("iphone-session-dark.png"), 240)}</div>`,
  },
  "social-preview.png",
);
await browser.close();

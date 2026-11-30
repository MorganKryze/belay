// The README's hero and the repository's social preview, composed from the captures already in
// docs/media/: the iPhone in front, the web app behind it. Both capture scripts end with it; run
// it alone with `pnpm exec tsx apps/web/demo/compose.ts` from the repository root. The phone's outline is drawn here in CSS.
// The mark is the web's logo.svg, the iPhone icon's ring and mountain, and « Belay » is set in the
// apps' display face, Archivo Expanded ExtraBold, from the web's own cut of it: nothing is fetched.
import { chromium, type Page } from "@playwright/test";
import { existsSync, readFileSync } from "node:fs";
import { join } from "node:path";
import { fileURLToPath } from "node:url";

const OUT = fileURLToPath(new URL("../../../docs/media/", import.meta.url));
const WEB = fileURLToPath(new URL("../", import.meta.url));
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

// The apps' colours: the background, the surface, the ink, the muted ink and the blue of the
// primary button, in light and dark (apps/web/src/index.css).
const THEME = {
  light: {
    ground: "#f3f5f5",
    surface: "#ffffff",
    ink: "#12181c",
    muted: "#4a555c",
    mark: "#1f4e8c",
  },
  dark: {
    ground: "#10151a",
    surface: "#182027",
    ink: "#eef2f3",
    muted: "#a9b5bc",
    mark: "#8db6ee",
  },
};
const face = readFileSync(join(WEB, "src/fonts/archivo-belay.woff2")).toString("base64");
const FACE_CSS = `
  @font-face { font-family: "Archivo Belay"; font-weight: 800;
    src: url(data:font/woff2;base64,${face}) format("woff2"); }
  .wordmark { font-family: "Archivo Belay"; font-weight: 800; font-synthesis: none; margin: 0;
    letter-spacing: 0; line-height: 1; }`;
// The ring in ink and the mountain in the blue, as the file draws them in each appearance.
const svg = readFileSync(join(WEB, "public/logo.svg"), "utf8").replace(
  /<style>.*<\/style>\s*/s,
  "",
);
const logo = (theme: keyof typeof THEME, size: number) =>
  (theme === "light"
    ? svg
    : svg.replace("#12181C", "#F3F5F5").replace("#1F4E8C", "#8DB6EE")
  ).replace("<svg ", `<svg width="${size}" height="${size}" role="img" aria-label="Belay" `);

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
// The hero at 1.5x; the social preview at the 1280 x 640 GitHub asks for.
const hero = await browser.newPage({
  viewport: { width: 1200, height: 700 },
  deviceScaleFactor: 1.5,
});
const card = await browser.newPage({
  viewport: { width: 1280, height: 640 },
  deviceScaleFactor: 1,
});
const shoot = async (page: Page, html: { css: string; body: string }, file: string) => {
  await page.setContent(
    `<!doctype html><style>${PHONE_CSS}${FACE_CSS}${html.css}</style>${html.body}`,
  );
  await page.evaluate(() => Promise.all([...document.images].map((i) => i.decode())));
  await page.evaluate(() => document.fonts.ready);
  await page.screenshot({ path: join(OUT, file) });
  console.log(`  ${file}`);
};

for (const theme of ["light", "dark"] as const) {
  const { ground, surface: frame, ink } = THEME[theme];
  await shoot(
    hero,
    {
      css: `
        body { margin: 0; width: 1200px; height: 700px; background: ${ground}; overflow: hidden; }
        .window { position: absolute; left: 430px; top: 110px; width: 730px; border-radius: 14px;
          background: ${frame}; box-shadow: 0 24px 60px rgb(0 0 0 / .16); overflow: hidden; }
        .bar { height: 26px; display: flex; gap: 7px; align-items: center; padding-left: 14px; }
        .bar i { width: 10px; height: 10px; border-radius: 50%; background: ${theme === "light" ? "#c9cfd2" : "#3a454d"}; }
        .lockup { position: absolute; right: 40px; top: 30px; display: flex; align-items: center;
          gap: 14px; color: ${ink}; }
        .lockup .wordmark { font-size: 46px; }
        .window img { display: block; width: 100%; }
        .a { position: absolute; left: 60px; top: 34px; }
        .b { position: absolute; left: 330px; top: 74px; }`,
      body: `
        <div class="lockup">${logo(theme, 52)}<h1 class="wordmark">Belay</h1></div>
        <div class="window"><div class="bar"><i></i><i></i><i></i></div>
          <img src="${need(`web-home-${theme}.png`)}"></div>
        <div class="a">${phone(need(`iphone-home-${theme}.png`), 290)}</div>
        <div class="b">${phone(need(`iphone-session-${theme}.png`), 270)}</div>`,
    },
    `hero-${theme}.png`,
  );
}

// The social preview, light only: the mark, the wordmark, the line and the platforms on the left.
const light = THEME.light;
await shoot(
  card,
  {
    css: `
      body { margin: 0; width: 1280px; height: 640px; background: ${light.ground}; overflow: hidden;
        font-family: -apple-system, "Segoe UI", system-ui, sans-serif; color: ${light.ink}; }
      .text { position: absolute; left: 80px; top: 120px; width: 580px; }
      .text svg { display: block; margin-left: -8px; }
      .wordmark { font-size: 96px; margin-top: 18px; }
      p { font-size: 32px; line-height: 1.3; margin: 26px 0 0; color: ${light.muted}; }
      small { display: block; margin-top: 30px; font-size: 22px; font-weight: 600; color: ${light.mark}; }
      .a { position: absolute; left: 700px; top: 56px; }
      .b { position: absolute; left: 960px; top: 120px; }`,
    body: `
      <div class="text">${logo("light", 104)}<h1 class="wordmark">Belay</h1>
        <p>Self-hosted strength training,<br>private by default.</p>
        <small>iPhone and Apple Watch · web · Android</small></div>
      <div class="a">${phone(need("iphone-home-light.png"), 240)}</div>
      <div class="b">${phone(need("iphone-session-dark.png"), 240)}</div>`,
  },
  "social-preview.png",
);
await browser.close();

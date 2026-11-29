# The README's pictures

Every file in this folder is generated, by two scripts. Nothing here is a real
person's data: both accounts are called "Demo", and their figures are made up.

| Command                 | Needs                                         | Writes                                             |
| ----------------------- | --------------------------------------------- | -------------------------------------------------- |
| `pnpm demo:capture:ios` | Xcode 27.2 or later, ffmpeg, `pnpm install`   | `iphone-*`, then `hero-*` and `social-preview.png` |
| `pnpm demo:capture`     | `pnpm install`, Playwright's Chromium, ffmpeg | `web-*`, then `hero-*` and `social-preview.png`    |

The hero and the social preview are drawn by
[`apps/web/demo/compose.ts`](../../apps/web/demo/compose.ts) from both sets: the
iPhone in front, the web app behind, on the apps' own colours, with the mark
([`logo.svg`](../../apps/web/public/logo.svg), the iPhone icon's ring and
mountain) and « Belay » set in the apps' display face, Archivo Expanded
ExtraBold, read from the web's own cut of it. Each script ends with it; it leaves them
as they are while one set is missing.

## The iPhone

```bash
pnpm demo:capture:ios
```

[`scripts/demo-capture-ios.sh`](../../scripts/demo-capture-ios.sh) creates a
simulator of its own (`belay-demo`, an iPhone 17 Pro; `BELAY_DEMO_DEVICE`
changes it), builds the app and its UI tests, and runs only
[`DemoCaptureTests`](../../apps/apple/BelayUITests/DemoCaptureTests.swift) with
`BELAY_DEMO_CAPTURE=1`. Without that variable each of its tests skips, so the
regular UI runs never take pictures. It waits while another `xcodebuild` runs
or the 1-minute load is 12 or more (`BELAY_LOAD_GATE`), builds niced, and
deletes its simulator at the end.

The app runs on its `demo` debug fixture (in
[`Fixture.swift`](../../apps/apple/Belay/Debug/Fixture.swift)): twelve weeks of
sessions, five weeks of weigh-ins, a waist, intake, supplements, a climb and
steps, its clock on Wednesday 7 October 2026, 17:30, and its instance answering
each sync, so nothing waits to be sent. The session pictures come from the
`workSet` fixture (warm-ups done, the first work set logged, its rest running)
and the summary from `demoFinished` (a session begun 55 minutes back, every set
logged). The simulator and the app run in English (United States): the test
launches the app with `-AppleLanguages (en) -AppleLocale en_US`, and the script
sets the simulator's own language and region before it boots it again.

| File                                                                 | What it shows                                                                            |
| -------------------------------------------------------------------- | ---------------------------------------------------------------------------------------- |
| `iphone-{home,program,history,body,tools,settings}-{light,dark}.png` | Home, the program, the history, Body, Tools, Settings.                                   |
| `iphone-session-{light,dark}.png`                                    | A session in progress, the rest timer running.                                           |
| `iphone-summary-{light,dark}.png`                                    | The summary of a finished session.                                                       |
| `iphone-{home,session}-large.png`                                    | Home and the session at a large accessibility text size, in light.                       |
| `iphone-clip.{gif,mp4}`                                              | The simulator's screen recorded during a scripted session: open it, log a set, the rest. |

Screenshots are taken at 3× and saved at 1.5× (603 px wide) in 256 colours, to
keep the repository light.

## The web

```bash
pnpm --filter @belay/web exec playwright install chromium   # once
pnpm demo:capture
```

It builds the web app, serves it on port 4183 (`DEMO_PORT` changes it), and
drives it with Playwright behind the e2e suite's fake server: no instance, no
network. The account's ten weeks of sessions, weigh-ins, steps, climbing and
intake are invented in [`apps/web/demo/data.ts`](../../apps/web/demo/data.ts),
and the clock stands on Wednesday 7 October 2026, 6 p.m. in Paris, so two runs
draw the same pictures. The spec lives in `apps/web/demo/` with its own
Playwright config; the e2e suite reads `apps/web/e2e/` only and never runs it.

| File                                       | What it shows                                                        |
| ------------------------------------------ | -------------------------------------------------------------------- |
| `web-{home,body,program}-{light,dark}.png` | Home, Body and the program editor on a 1440 × 900 screen, at 1.5×.   |
| `web-clip.{gif,mp4}`                       | A weigh-in typed on the home page, then the Body page and its trend. |

## Both

| File                    | What it shows                                                                      |
| ----------------------- | ---------------------------------------------------------------------------------- |
| `hero-{light,dark}.png` | The README's hero: two iPhones in front of the web app's home page.                |
| `social-preview.png`    | 1280 × 640, iPhone only, for the repository's social preview (Settings › General). |

The GIFs are what the README shows, since GitHub plays no video from a
repository path; the MP4s are for sharing elsewhere.

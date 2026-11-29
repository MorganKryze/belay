# The README's pictures

Every file in this folder is generated. Nothing here is a real person's data:
the account is called "Demo", and its ten weeks of sessions, weigh-ins, steps,
climbing and intake are invented in
[`apps/web/demo/data.ts`](../../apps/web/demo/data.ts).

## Regenerate them

```bash
pnpm install
pnpm --filter @belay/web exec playwright install chromium   # once
pnpm demo:capture
```

It builds the web app, serves it on port 4183 (`DEMO_PORT` changes it), and
drives it with Playwright behind the e2e suite's fake server: no instance, no
network, no account. The clock stands on Wednesday 7 October 2026, 6 p.m. in
Paris, so two runs draw the same pictures. The clips need `ffmpeg` on the
`PATH`. A full run takes about a minute.

The spec lives in `apps/web/demo/`, with its own Playwright config; the e2e
suite reads `apps/web/e2e/` only and never runs it.

## What it writes

| File                                                                | What it shows                                                                   |
| ------------------------------------------------------------------- | ------------------------------------------------------------------------------- |
| `phone-{home,sessions,session,summary,body,tools}-{light,dark}.png` | The key screens on a 390 × 844 phone, at 2×.                                    |
| `desktop-{home,body,program}-{light,dark}.png`                      | Home, Body and the program editor on a 1440 × 900 screen, at 1.5×.              |
| `clip-session.{gif,mp4}`                                            | A session in progress: open it from the home page, log a set, the rest starts.  |
| `clip-weigh-in.{gif,mp4}`                                           | A weigh-in typed on the home page, then the Body page and its trend.            |
| `hero-{light,dark}.png`                                             | The README's hero: the computer's home page with the phone's session in front.  |
| `social-preview.png`                                                | 1280 × 640, for the repository's social preview (Settings › General on GitHub). |

The GIFs are what the README shows, since GitHub plays no video from a
repository path; the MP4s are for sharing elsewhere.

## The iPhone, optionally

```bash
xcrun simctl boot "iPhone 17"   # any installed iPhone simulator
pnpm demo:capture:ios
```

[`scripts/demo-capture-ios.sh`](../../scripts/demo-capture-ios.sh) builds the
native app for the simulator, launches it on its debug fixture accounts
(`weeks`, `trend`, `workSet`; made-up people, no server) in light and dark,
and writes `ios-<fixture>-<light|dark>.png` and a short `ios-clip.mp4`. The
simulator cannot tap, so it captures the screen each fixture opens on. It
needs Xcode and a booted simulator that nothing else is using.

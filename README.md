<div align="center">

<picture>
  <source media="(prefers-color-scheme: dark)" srcset="apps/web/icons/lockup-dark.svg">
  <img src="apps/web/icons/lockup-light.svg" alt="Belay" height="56">
</picture>

**Self-hosted strength training, private by default.**

[![CI](https://github.com/MorganKryze/belay/actions/workflows/ci.yml/badge.svg)](https://github.com/MorganKryze/belay/actions/workflows/ci.yml)
[![CodeQL](https://github.com/MorganKryze/belay/actions/workflows/codeql.yml/badge.svg)](https://github.com/MorganKryze/belay/actions/workflows/codeql.yml)
[![OpenSSF Scorecard](https://api.scorecard.dev/projects/github.com/MorganKryze/belay/badge)](https://scorecard.dev/viewer/?uri=github.com/MorganKryze/belay)
[![License: AGPL-3.0](https://img.shields.io/badge/license-AGPL--3.0-1F4E8C.svg)](LICENSE)

[![iPhone](https://img.shields.io/badge/iPhone-native%20SwiftUI-000000?logo=apple&logoColor=white)](apps/apple/README.md)
[![Apple Watch](https://img.shields.io/badge/Apple%20Watch-watchOS%2026-000000?logo=apple&logoColor=white)](apps/apple/README.md)
[![Web](https://img.shields.io/badge/web-installable%20PWA-1F4E8C?logo=pwa&logoColor=white)](docs/self-hosting.md)
[![Android](https://img.shields.io/badge/Android-Capacitor-3DDC84?logo=android&logoColor=white)](apps/mobile/README.md)
[![Image](https://img.shields.io/badge/image-ghcr.io-2496ED?logo=docker&logoColor=white)](https://github.com/MorganKryze/belay/pkgs/container/belay)
[![Languages](https://img.shields.io/badge/languages-fran%C3%A7ais%20%C2%B7%20English-12181C)](apps/web/src/i18n)

</div>

> To belay is to hold the rope for your climbing partner so they don't fall.
> Belay does that for training.

<div align="center">

<picture>
  <source media="(prefers-color-scheme: dark)" srcset="docs/media/hero-dark.png">
  <img src="docs/media/hero-light.png" alt="Belay on two iPhones in front of the web app on a computer. The first iPhone shows Home: the day's session, today's weigh-in, intake and activity, and the weight trend. The second shows a session in progress, its first work set logged and the rest timer running. Behind them, the same home page in a browser, under the Belay mark and name." width="100%">
</picture>

</div>

---

Belay is a training log you host yourself, for you and the people you train
with: friends, a family, a small club. It tracks strength sessions and body
weight, runs your own programs, and explains every number it shows. It works on
the gym floor with no signal, and nothing you log leaves your devices except to
the instance you chose.

Belay ships **on the iPhone first**: a native SwiftUI app, with an Apple Watch
app alongside. The same account also works in any browser, as an installable
web app, and on Android.

It is written **French first** (the people it was built for train in French)
and speaks English as well. It follows your device's language, and Settings
switches it; the pictures below are in English.

**Who it is for**

- People who lift with a program, often while losing fat, and want rules they
  can check rather than a black box.
- Small groups who cheer each other on: you choose what to share, with whom,
  one kind of data at a time. Victories are celebrated, absences never
  mentioned, nobody is ranked.
- Self-hosters who already run an OpenID Connect provider and a reverse proxy,
  and want health data to stay on a machine they control.

> Belay is not medical advice.

## A tour

The pictures below come from the iPhone app on a demo account with invented
data, captured by scripts anyone can run ([how](docs/media/README.md)).

### On the gym floor

<table>
<tr>
<td width="33%" valign="top"><img src="docs/media/iphone-clip.gif" alt="A clip of a session in progress on an iPhone: the session opens from Home, the first work set is logged with one tap, and the rest timer counts down." width="100%"></td>
<td width="33%" valign="top"><picture><source media="(prefers-color-scheme: dark)" srcset="docs/media/iphone-session-dark.png"><img src="docs/media/iphone-session-light.png" alt="A session in progress on an iPhone: the first work set of the exercise is logged and the rest timer runs at the foot of the screen." width="100%"></picture></td>
<td width="33%" valign="top"><picture><source media="(prefers-color-scheme: dark)" srcset="docs/media/iphone-summary-dark.png"><img src="docs/media/iphone-summary-light.png" alt="The summary of a finished session on an iPhone: its duration, its sets and volume, and the record set over last time." width="100%"></picture></td>
</tr>
</table>

- **One hand, no signal.** Each set is prefilled from last time; one tap logs
  it and starts the rest. The app keeps what it needs on the phone, works
  offline for hours or days, and syncs when the network is back, the effort
  you felt after each session included.
- **Progress you can follow.** Double progression, warm-up sets worked out from
  your working load, records called out at the end of the session.
- **On the lock screen.** A Live Activity shows the exercise, the set and the
  timers, never a load or a body figure, and the Apple Watch app comes with
  the iPhone app.

### Your body as a trend

<table>
<tr>
<td width="33%" valign="top"><picture><source media="(prefers-color-scheme: dark)" srcset="docs/media/iphone-home-dark.png"><img src="docs/media/iphone-home-light.png" alt="Home on an iPhone: the day's session with a button to see it, today's activity, weigh-in and intake, and the weight trend card." width="100%"></picture></td>
<td width="33%" valign="top"><picture><source media="(prefers-color-scheme: dark)" srcset="docs/media/iphone-body-dark.png"><img src="docs/media/iphone-body-light.png" alt="Body on an iPhone: the 7-day average weight, its weekly rate of loss, and the chart of daily weigh-ins under the average line." width="100%"></picture></td>
<td width="33%" valign="top"><img src="docs/media/iphone-home-large.png" alt="Home on an iPhone at a large accessibility text size: the same cards, their text larger and wrapped." width="100%"></td>
</tr>
</table>

- **Weekly averages, not daily noise.** The scale swings with water and salt;
  Belay reads the trend, and the loss rate in percent of body weight per week.
- **Everything in one place.** Weigh-ins, waist and other measurements, intake,
  steps, supplements, climbing and cardio. Apple Health receives your sessions
  and weigh-ins, and can send weigh-ins and steps back in.
- **Readable at any size.** The app follows the system's text size into the
  accessibility sizes (right).

### Programs, history and tools

<table>
<tr>
<td width="33%" valign="top"><picture><source media="(prefers-color-scheme: dark)" srcset="docs/media/iphone-program-dark.png"><img src="docs/media/iphone-program-light.png" alt="The program on an iPhone: its sessions in turn, each with its exercises." width="100%"></picture></td>
<td width="33%" valign="top"><picture><source media="(prefers-color-scheme: dark)" srcset="docs/media/iphone-history-dark.png"><img src="docs/media/iphone-history-light.png" alt="The history on an iPhone: weeks of sessions, the most recent first." width="100%"></picture></td>
<td width="33%" valign="top"><picture><source media="(prefers-color-scheme: dark)" srcset="docs/media/iphone-tools-dark.png"><img src="docs/media/iphone-tools-light.png" alt="Tools on an iPhone: one-rep max, plates, warm-up, energy, protein, projection, BMI and body fat, all calculated on the device." width="100%"></picture></td>
</tr>
</table>

- **Your own programs.** As many as you like, each with as many sessions as you
  want, run in turn or on fixed weekdays. Edit them in comfort on a computer,
  pick the active one on your phone. A rest day is a rest day, never a missed
  one.
- **Rules with sources.** Every tool and every rule shows its formula, its
  sources and its limits inside the app. The whole list is in
  [the science behind Belay](docs/science.md).

### Also on the web

<table>
<tr>
<td width="67%" valign="top"><picture><source media="(prefers-color-scheme: dark)" srcset="docs/media/web-program-dark.png"><img src="docs/media/web-program-light.png" alt="The program editor in a browser: the sessions of the active program, each with its exercises, sets, rep ranges, effort targets and rests." width="100%"></picture></td>
<td width="33%" valign="top"><img src="docs/media/web-clip.gif" alt="A clip of the web app in a phone-sized browser: a weigh-in typed on the home page, then the Body page with the weekly average and the chart." width="100%"></td>
</tr>
</table>

The same account in any browser, installable as an app and offline as well:
the comfortable place to edit a program. On Android, the web app runs inside a
Capacitor shell.

## Privacy

<img src="docs/media/iphone-settings-light.png" align="right" width="220" alt="Settings on an iPhone: the account signed in to its instance, and the app's settings.">

Belay is built so that "who sees my data?" has a short answer.

- **Your instance, nobody else's.** The project runs no service. Nothing leaves
  your device except to the instance you sign in to, which you or someone you
  trust runs.
- **No telemetry.** No analytics, no crash reporter, no ads, no third-party
  script in the app.
- **Offline first.** What you log is kept on your device and synced to your
  instance when there is a network. The tools calculate on the device.
- **Or no server at all.** On the iPhone, local mode keeps everything on the
  phone and sends nothing anywhere; erasing it from Settings removes it all,
  except what Belay wrote to Apple Health, which stays there.
- **A minimal account.** Belay has no passwords of its own: it signs you in
  through the operator's OpenID Connect provider and keeps an identifier and a
  display name, never your e-mail address.
- **Consent, then deletion.** An instance stores none of your records until you
  agree to its notice, and you can erase your account and every row tied to it
  yourself.
- **Honest limits.** Belay does not encrypt end to end: the administrator of an
  instance can technically read it. Host it for people who trust you.

The details are in [PRIVACY.md](PRIVACY.md), and the operator's side in the
[threat model](docs/threat-model.md).

## Platforms

| Platform                 | Built with                      | Notes                                                                                                                     |
| ------------------------ | ------------------------------- | ------------------------------------------------------------------------------------------------------------------------- |
| **iPhone**, the main app | Native SwiftUI                  | Live Activities, Apple Health, offline. Built from [`apps/apple`](apps/apple/README.md).                                  |
| **Apple Watch**          | Native SwiftUI, watchOS 26      | Carried by the iPhone app, signed in through it.                                                                          |
| **Web**                  | React PWA                       | Installable from the browser, offline; the place to edit programs on a computer.                                          |
| **Android**              | Capacitor, wrapping the web app | Health Connect, a session notification. Built from [`apps/mobile`](apps/mobile/README.md); tested on the emulator so far. |
| **Server**               | Hono, PostgreSQL                | One signed Docker image, run with Compose. Row-level security per person.                                                 |

The apps sign in to any Belay instance and need nothing set on it: see
[the phone apps](docs/phone-apps.md).

This release raises the sync contract to version 2: update the instance and
every app the same day. Until both sides speak the same version, an app keeps
what you log on the device: nothing is sent or lost, and it catches up after
the update.

## Quick start

Belay is in pre-release: the images are tagged `0.5.0-rc.N`, and `latest`
moves only with the first stable version. You need Docker with Compose, an
OpenID Connect provider (Keycloak, Authentik, Pocket ID or any standard one)
and a reverse proxy that terminates TLS.

1. Register a **confidential** OIDC client with the redirect URI
   `https://<your-domain>/auth/callback`.
2. Create the env file, then fill in the three secrets, your address and the
   OIDC client, as [self-hosting](docs/self-hosting.md) lists them:

   ```sh
   git clone https://github.com/MorganKryze/belay.git && cd belay
   cp .env.example docker/.env
   ```

3. Set `BELAY_IMAGE=ghcr.io/morgankryze/belay:<tag>` in `docker/.env`, one of
   the [published tags](https://github.com/MorganKryze/belay/pkgs/container/belay),
   then start it:

   ```sh
   docker compose -f docker/compose.yaml up -d
   ```

4. Point your reverse proxy at `127.0.0.1:3000`. `GET /healthz` answers
   `{"ok":true}` once the database is reachable.

Every variable, updates, backups, the operator's command and the PostgreSQL
upgrade path are in [self-hosting](docs/self-hosting.md).

## Documentation

<table>
<tr><td><strong>Run it</strong></td><td>
<a href="docs/self-hosting.md">Self-hosting</a> ·
<a href="docs/phone-apps.md">The phone apps</a> ·
<a href="docs/threat-model.md">Threat model</a>
</td></tr>
<tr><td><strong>Understand it</strong></td><td>
<a href="docs/science.md">The science behind the tools</a> ·
<a href="PRIVACY.md">Privacy</a>
</td></tr>
<tr><td><strong>Build it</strong></td><td>
<a href="docs/development.md">Development</a> ·
<a href="apps/apple/README.md">iPhone and Watch</a> ·
<a href="apps/mobile/README.md">Android</a> ·
<a href="docs/media/README.md">The README's pictures</a>
</td></tr>
</table>

Everything is listed in [docs/](docs/README.md).

## Contributing

Belay is young and has opinions; bugs and ideas are welcome in the
[issues](https://github.com/MorganKryze/belay/issues). Leave your own health
data out of screenshots and logs. To work on the code, start with
[development](docs/development.md): a pnpm workspace with `apps/server` (Hono),
`apps/web` (React PWA), `apps/mobile` (Android), `apps/apple` (iPhone and
Watch) and `packages/shared`. When a screen changes, `pnpm demo:capture:ios`
(Xcode and a simulator) and `pnpm demo:capture` (web) regenerate every picture
above.

## Colophon

A colophon tells how the book was made, so here is mine: TypeScript, React,
Hono and PostgreSQL, SwiftUI for the iPhone and the Watch, and
[Claude Code](https://claude.com/claude-code) drafting at my side, never on
autopilot. The taste, the reviews and the final word stay mine; the tests, the
CI and the public history keep me honest.

The exercise library comes from
[exercises-dataset](https://github.com/MorganKryze/exercises-dataset) (MIT, by
Hasan Emir Yıldırım), its text only, and the body map's outlines from
[react-native-body-highlighter](https://github.com/HichamELBSI/react-native-body-highlighter)
(MIT, by Hicham Elabbassi). Their notices are in
[THIRD_PARTY_NOTICES.md](THIRD_PARTY_NOTICES.md).

## License

Free software under [AGPL-3.0](LICENSE): use it, modify it, share it. If you
run a modified Belay for other people over a network, you offer them its
source code too.

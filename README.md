# Belay

To belay is to hold the rope for your climbing partner so they don't fall.
Belay does that for training: a self-hosted tracker for fat loss and strength
training, built for friends who cheer each other on.

- **Rules with sources.** Weekly averages instead of daily noise, loss rate in
  percent per week, fractional sets per muscle, double progression. Every rule
  shows its formula, its sources and its limits, inside the app.
- **Private by default.** You see your own data. You choose what to share, with
  whom, one kind of data at a time. Victories get celebrated; absences never get
  mentioned; nobody gets ranked.
- **Built for the gym floor.** Installs as an app, works offline for hours or
  days, syncs when the network is back, usable with one hand.
- **Your own programs.** Keep as many programs as you like, each with as many
  sessions as you want. Edit them in comfort on a computer, then pick the
  active one on your phone. Each program runs its sessions in turn or on fixed
  weekdays, and a rest day is just a rest day, never a missed one.

> Belay is not medical advice.

Status: early development. The first milestone is the foundation: sign-in,
database and an installable offline shell.

## Self-hosting

Requirements: Docker with Compose, an OpenID Connect provider (Keycloak,
Authentik, Pocket ID or any other standard one) and a reverse proxy that
terminates TLS on the same host. Belay has no accounts of its own.
The iPhone app's sign-in needs the provider to put `auth_time` in the ID token
(the providers above do).

1. Register a **confidential** OIDC client:
   - redirect URI: `https://<your-domain>/auth/callback`
   - post-logout redirect URI: `https://<your-domain>/`
   - scopes: `openid profile`
2. Create the env file. Compose reads one `.env` next to `docker/compose.yaml`,
   for its own substitutions and as the app's environment:

   ```bash
   cp .env.example docker/.env
   ```

   If you downloaded only `compose.yaml`, put `.env` beside it. Then fill it in:
   - `POSTGRES_PASSWORD`: `openssl rand -hex 24`. It goes into a database URL,
     so keep it URL-safe.
   - `BELAY_APP_PASSWORD`: `openssl rand -hex 24`, URL-safe too. Belay
     connects to the database as the `belay_app` role with this password; the
     owner account of `POSTGRES_PASSWORD` only runs the migrations at startup.
   - `SESSION_SECRET`: `openssl rand -hex 32`.
   - `PUBLIC_URL`: the https address people will use.
   - `OIDC_ISSUER`: the issuer URL your provider publishes at
     `/.well-known/openid-configuration` (for Keycloak,
     `https://<host>/realms/<realm>`; for Authentik,
     `https://<host>/application/o/<slug>/`), with `OIDC_CLIENT_ID` and
     `OIDC_CLIENT_SECRET` from step 1.
   - `OIDC_NAME_CLAIM`: the claim shown as the display name (default `name`,
     falling back to `preferred_username`). `email` is refused: Belay never
     stores e-mail addresses.
   - `OIDC_REQUIRED_ROLE` (optional): only people whose ID token holds this
     role may sign in; everyone else sees a "no access" message and nothing
     is stored. `OIDC_ROLES_CLAIM` is where to look, as a dotted path (default
     `groups`, as Pocket ID and Authentik send it; `realm_access.roles` or
     `resource_access.<client-id>.roles` for Keycloak). Keycloak does not put
     client roles in the ID token by default: add a mapper with "Add to ID
     token" turned on. The role is checked at each sign-in, so removing it
     does not end a session already open, which lasts until it expires (at
     most `SESSION_MAX_DAYS`).

   - Privacy settings (all optional, served to the apps at
     `/api/instance`; empty or unset means not given):
     `BELAY_OPERATOR_NAME` is your name or your organisation's, as the
     controller of the data, one line of plain text (120 characters at most).
     `BELAY_OPERATOR` (who runs the instance), `BELAY_PRIVACY_CONTACT` (where
     to ask about personal data) and `BELAY_SUPPORT_CONTACT` (where to ask for
     help) are each an e-mail address or an `https` URL, and Belay refuses to
     start on anything else. `BELAY_DATA_LOCATION` is one line of plain text
     (200 characters at most) saying where the data is kept.
     `BELAY_BACKUP_DAYS` is the number of days you keep backups, as a whole
     number; it only states your practice, Belay makes no backups itself.
     Whoever runs the instance is the controller of what it holds: fill these
     in so the people on it know whom to ask.

   The three secrets are empty in the example on purpose: Compose and the app
   refuse to start until you set them.

3. Choose the image, then start it:
   - **Release image** (the default): `ghcr.io/morgankryze/belay:latest` follows
     the newest stable version tag; pre-releases (tags with a `-`) never move
     it. To pin a version, set `BELAY_IMAGE=ghcr.io/morgankryze/belay:1.2.3`
     (or the version you want) in `docker/.env`.
   - **From source**: run `docker build -f docker/Dockerfile -t belay:dev .`,
     then set `BELAY_IMAGE=belay:dev` in `docker/.env` (or in your shell).

   Then start it:

   ```bash
   docker compose -f docker/compose.yaml up -d
   ```

4. Point your reverse proxy at `127.0.0.1:3000`. Compose publishes Belay on
   loopback only (`BELAY_PORT` in `.env` changes the port), and that is
   deliberate: Docker publishes ports around host firewalls such as ufw, so
   binding every interface would expose the app without TLS.

### Running it

- `GET /healthz` reports health: `{"ok":true}`, or 503 when the database is
  unreachable. Migrations run at startup.
- The app boots and serves the PWA even when your identity provider is down:
  sign-in then shows a message on the home page, and you can try again.
- To update a release image, run `docker compose -f docker/compose.yaml pull`,
  then `up -d` again. From source, rebuild the image, then `up -d`. An installed
  app applies a new version on the launch after the one that downloaded it, once
  the app has been fully closed.
  This version cannot be rolled back to an earlier image without restoring the
  database: back up first.
- Coming from a version without `BELAY_APP_PASSWORD`: add it to `.env` and
  take the new `compose.yaml` before `up -d`, or the app refuses to start
  (it no longer connects as the database owner). That update also signs
  everyone out once.
- Your data lives in the `belay_db` volume of the `belay` Compose project.
  `down -v` deletes it. See the threat model below.

### Consent and account deletion

- None of a person's records is accepted by the instance until they agree to
  its current privacy notice (signing in stores only their identifier and
  display name): until then `/api/sync` answers 403
  (`consent_required`). The agreement is recorded per account with its version
  and time; a new version of the notice asks again.
- The app records an agreement with `POST /api/consent` and the body
  `{ "version": <n>, "account": "<id>", "at": "<iso time>" }`, where `account`
  is the signed-in account's id. It answers 204. A version other than the
  current one gets 409 (`consent_version`), a missing account or time 400
  (`invalid`), another account's id 409 (`wrong_account`), and a body over
  1 KiB 413 (`too_large`).
- A person deletes their own account with `POST /api/me/delete` and the body
  `{ "account": "<id>" }`, the id of the account the screen shows. It erases
  the account and every row tied to it at once, ends its sessions and answers
  with a 204. Nothing is deleted when the request fails: a missing `account`
  gets 400 (`invalid`), another account's id 409 (`wrong_account`), and a body
  over 1 KiB 413 (`too_large`). The server logs
  `account deleted: <id> at <iso time>`, and nothing else about the person.
  Another device still signed in to that account gets 410 (`account_deleted`)
  on its next call, this route included, which lets it erase its local copy.

### The operator's command

For a person who can no longer sign in (a changed identity at your provider,
say), run in the image, from the folder holding `compose.yaml`:

```sh
docker compose exec -T app node admin.js rebind --from <issuer> <subject> --to <issuer> <subject>
docker compose exec -T app node admin.js delete --issuer <issuer> --subject <subject>
docker compose exec -T app node admin.js delete --id <account id>
```

- `rebind` moves an account to a new identity and ends its sessions; the next
  sign-in with the new identity opens it. The new issuer must be your
  `OIDC_ISSUER`, unless you add `--force-issuer`. It refuses an unknown
  identity, and a new identity another account already has.
- `delete` erases an account as the person's own deletion does, by identity or
  by `--id`. It prints, and logs, only `account deleted: <id> at <iso time>`.
  It exits 1 when no account matches.
- The command connects as the database owner through `DATABASE_URL` and reads
  only an account's id and identity. The issuer and subject you type stay in
  your shell history: clear them from it if that matters to you.

### Backups and deletions

A backup taken before a deletion holds the deleted person's data again once
restored. Keep the server's logs for as long as you keep backups, outside the
container: Compose drops a container's logs when it recreates it, which every
upgrade does. One way is the journald logging driver on the `app` service
(`logging: { driver: journald }` in `docker/compose.yaml`, then
`journalctl CONTAINER_NAME=<container>`); another is
`docker compose logs app >> belay-app.log` before each upgrade. After a
restore, read them for the `account deleted: <id> at …` lines dated after the
backup, and replay each with `node admin.js delete --id <id>`. A dump of the
database alone (`pg_dump`, what most backup containers take) holds no roles:
restoring it into an empty database needs `belay` and `belay_app` to exist
first (the new container creates `belay`; create `belay_app` with the password
of `BELAY_APP_PASSWORD`). A `pg_dumpall` dump, as in the upgrade below, holds
them.
State how long you keep backups in `BELAY_BACKUP_DAYS`.

### Upgrading PostgreSQL to a new major version

A new major version cannot open the data directory of the previous one, so
moving the `db` image to a new major (for example 18 to 19) needs a dump and a
restore. Run these from the folder holding `compose.yaml`, with the old image
still in place:

```sh
docker compose up -d db
docker compose exec -T db pg_dumpall -U belay > belay-dump.sql
docker compose down
docker volume rm belay_db      # only once the dump is not empty
```

Then take the new `compose.yaml`, start the new database on the fresh volume,
restore, and start Belay:

```sh
docker compose up -d db
docker compose exec -T db psql -U belay -d postgres < belay-dump.sql
docker compose up -d
```

The restore says that the role `belay` and the database `belay` already exist:
the new container made them at its first start, so both lines are expected. The
volume's name starts with the folder holding `compose.yaml` (`belay_db` in a
folder named `belay`): `docker volume ls` shows it.

The dump holds your health data: store it like the volume, and delete it once
you have checked the restore.

### Exercise loops (optional)

Belay can show a short looping video of each exercise. It ships none: the
operator of an instance provides them, and an instance without them simply
shows none.

- Put one file per exercise in a folder, named by the exercise's 4-digit
  library number (`0025.mp4`; the number after `ds:` in the library). MP4
  (H.264), square, a few hundred kilobytes at most; files over 8 MiB are
  refused.
- Mount the folder read-only and point `BELAY_MEDIA_DIR` at it (commented
  example in `docker/compose.yaml` and `.env.example`). The files must be
  readable by the container's `node` user. Belay refuses to start if the
  variable points at no folder.
- Loops are served only to people signed in on your instance, never
  cached by shared proxies, and kept on each phone for offline use (at
  most 150 loops for 30 days, deleted at sign-out).
- **The operator alone is responsible for the media they mount and show.**
  The Belay project declines all responsibility for it. Most exercise videos
  are licensed for private use; Belay's repository, images and releases
  contain none, and its import refuses media fields.
- Someone without an account learns nothing: without a session, an instance
  with loops answers exactly like one without, for every address.

### The phone apps

Anyone can build the iPhone app or the Android app and point it at any Belay
instance. There is nothing to set on the instance, but it needs this release of
Belay or a later one.

- The iPhone app is native, written in SwiftUI, and built from `apps/apple`: the
  steps are in [`apps/apple/README.md`](apps/apple/README.md). The Android app
  wraps the same web app the browser runs and is built from `apps/mobile`: the
  steps are in [`apps/mobile/README.md`](apps/mobile/README.md). The iPhone app
  carries an Apple Watch app (watchOS 26.0), built and installed with it.
- The server accepts two kinds of requests from the apps. The Android app's web
  view runs from the origin `https://localhost`, which the server accepts for
  `/api`, `/media`, `/auth/native` and `/auth/logout` only, and never with
  cookies. The native iPhone app sends no Origin at all, as any app outside a
  browser. Both send their own token instead of a cookie. Any other form of
  `localhost` (`http`, another port, a longer host name) gets nothing.
- The identity provider's client and its redirect URI do not change. The apps
  sign in through the server, which stays the provider's only client.

While a session is open, the iPhone's lock screen (and the Dynamic Island)
shows its exercise, its set and its timers, never a load or a body figure.
Nothing leaves the phone for it: the app draws it from what it already holds.
iOS's own switch turns it off, in **Settings › Belay › Live Activities**.

With **Settings › Apple Health** on, the iPhone app adds to the iPhone's Health
app each session you finish and each weigh-in, from the moment you turn it on;
it is off until you do, and the browser never has it. Two imports sit under the
switch:

- **Import weigh-ins from Health** brings the whole weigh-in history Health
  holds the first time, from a connected scale or another app, then each new
  one. They sync to your instance like weigh-ins you typed, and a weigh-in
  already in Belay is never replaced.
- **Import steps from Health** brings the step totals of today and the 6 days
  before. A day further back keeps the total it had when it left that window.

The details are in [`apps/apple/README.md`](apps/apple/README.md#apple-health).

The Android app is the same on its own phone: while a session is open, an
ongoing notification (a Live Update on Android 16) shows the exercise, the set
and the timers, drawn from what the app already holds, and the end of a rest
rings on time with the app closed. With **Settings › Health Connect** on, it
adds each finished session and each weigh-in to Health Connect. It can import
the weigh-ins dated from the day you turn the import on, and its history action
brings the older ones once. That action asks for Health Connect's history
permission where the phone offers it; otherwise Health Connect gives nothing
older than 30 days before you first allowed Belay. Android v1 is tested on the
emulator only; the details are in [`apps/mobile/README.md`](apps/mobile/README.md).

## Threat model

Read this before hosting Belay for anyone else.

- **The administrator of an instance can technically read its data.** Belay
  does not use end-to-end encryption; an administrator commits not to look.
  Host it for people who trust you.
- **Encryption at rest is your job.** The `belay_db` volume holds health data:
  put it on an encrypted disk and encrypt your backups. That protects against a
  stolen disk or a leaked backup, not against the administrator.
- **Inside the app**, Belay connects to the database as `belay_app`, a role
  that owns no table; the owner account only runs the migrations at startup.
  Row-level security limits every query to the signed-in person's rows, which
  guards against a bug in the application logic, such as a query that forgets
  its user filter. An SQL injection could not change the schema, leave the
  role or read the sessions table, but it could still claim to be another
  person and read their data. Parameterised queries are what prevent
  injection.
- **Sign-in** goes through your OIDC provider. The browser never sees an
  identity token: the server keeps the session and gives the browser an
  `HttpOnly` cookie. The database stores each session token only as a hash
  keyed from `SESSION_SECRET`, so write access to the database alone cannot
  create a session. A session lasts `SESSION_TTL_DAYS` (30) after its last
  use and never more than `SESSION_MAX_DAYS` (90) after sign-in. Disabling
  someone at your identity provider does not end an active Belay session: it
  runs until that deadline, at most `SESSION_MAX_DAYS` days.
- **The iPhone app** keeps its session token in the iOS Keychain, on this
  device only and outside backups, and sends it as an `Authorization: Bearer`
  header. It signs in through a system sheet with a PKCE challenge of its own:
  the one-time code the sheet brings back is worth nothing without the
  verifier the app kept, so an app that catches the code cannot spend it.
  PKCE does not stop another app from opening a sheet of its own on your
  instance and getting its own code, so the app's sign-in always asks your
  provider to show its login, even when you are already signed in there. What
  remains: if you type your password into a sign-in sheet that another app
  opened, that app gets a session. Another website cannot make a browser send
  the bearer header, so the bearer API is not open to cross-site request
  forgery. Any app on the phone
  can call the API from the same origin, but without the token it gets what a
  stranger gets. Signing out deletes the token on the phone and the session on
  the server. A token lives as long as a session (`SESSION_TTL_DAYS` after its
  last use, `SESSION_MAX_DAYS` at most), and a stolen, unlocked phone holds the
  session just as it would hold a browser's cookie.
- **The Apple Watch app** uses the iPhone's session. The iPhone hands it over
  the paired devices' encrypted link, only when the watch asks, and the watch
  keeps it in its own Keychain, on that watch only. Signing out on the iPhone
  ends the session on the instance too; signing out on the watch drops only
  the watch's copy. A watch with no passcode is open to whoever wears it.
- **The Android app** keeps its token sealed by a key in the Android Keystore,
  outside backups, and signs in the same way, through a private browser tab.
  Its origin, `https://localhost`, is not private to it: a page served at
  `https://localhost` somewhere else gets only a stranger's view, never
  credentials or the token. A debug build can be opened over USB, so keep it
  to the emulator until there is a release build.
- **Apple Health and Health Connect**: what the phone apps read from them leaves
  the phone only as imported weigh-ins, and only after you accept the sheet that
  names your instance. The workouts they read to avoid counting a session twice
  are neither stored nor sent.
- **Media**: with `BELAY_MEDIA_DIR` set, `/media/exercises/<number>` serves
  files of that folder to signed-in people only: four digits, regular files
  of 8 MiB at most, inside the folder (links leaving it are refused).
- **Consent and deletion**: the instance accepts a person's data only after
  they agreed to its notice, and a person can erase their account and all its
  rows. A deletion does not reach backups: replay it after a restore, as
  described under "Backups and deletions".
- **Minimal data**: from your identity provider, Belay keeps an identifier and a
  display name. Never your e-mail address.

## Contributing

You need Node 26 (see `.nvmrc`), pnpm, and Docker. The repository is a pnpm
workspace: `apps/server` (Hono), `apps/web` (React PWA) and `packages/shared`.

```bash
pnpm install
docker run -d --name belay-dev-db -e POSTGRES_PASSWORD=dev -e POSTGRES_DB=belay \
  -p 127.0.0.1:5432:5432 postgres:19-alpine
cp .env.example .env
```

The database takes port 5432: stop a local Postgres first, or change the host
port, the middle field of `-p 127.0.0.1:5432:5432` (and the port in
`DATABASE_URL`). Remove it with `docker rm -fv belay-dev-db`; `-v` also drops its
anonymous volume.

In development the server reads the **repository-root** `.env`, not
`docker/.env`. Edit it first:

- add `DATABASE_URL=postgres://postgres:dev@localhost:5432/belay`, or point it
  at any Postgres 19 (the Compose `db` service is not published to the host),
  and `APP_DATABASE_URL=postgres://belay_app:dev-app@localhost:5432/belay`
  (any password: the server gives it to the `belay_app` role at startup);
- set `PUBLIC_URL=http://localhost:5173` so the OIDC redirect goes through the
  Vite proxy, and register `http://localhost:5173/auth/callback` on a dev OIDC
  client;
- fill in `SESSION_SECRET` and the `OIDC_*` values. `POSTGRES_PASSWORD` is only
  for Compose.

Then start both halves:

```bash
pnpm --filter @belay/server dev
pnpm --filter @belay/web dev   # http://localhost:5173
```

CI runs `pnpm lint`, `pnpm typecheck`, `pnpm test` (starts PostgreSQL through
Testcontainers, so it needs Docker), `pnpm build`, `pnpm size` (bundle budget)
and `pnpm e2e` (Playwright: install its browser once with
`pnpm --filter @belay/web exec playwright install chromium`). It also builds
the image and runs `scripts/smoke.sh <image>` against it. `pnpm format` fixes
formatting.

## Colophon

A colophon tells how the book was made, so here is mine: TypeScript, React,
Hono and PostgreSQL, and [Claude Code](https://claude.com/claude-code) drafting
at my side, never on autopilot. The taste, the reviews and the final word stay
mine; the tests, the CI and the public history keep me honest.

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

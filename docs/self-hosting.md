# Self-hosting Belay

Everything an operator needs: install, run, update, back up, and the one command
for the cases the app cannot handle. Read the [threat model](threat-model.md)
before you host Belay for anyone else.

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

## Running it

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
  `down -v` deletes it. See the [threat model](threat-model.md).

## Consent and account deletion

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

## Before you invite people

Belay starts without the privacy settings, but the people you invite then read
« not given » where your name and contacts should be. At start, the server
logs `privacy settings not set: …` with the names (never the values) of what is
still missing: `BELAY_OPERATOR_NAME`, and one contact, `BELAY_SUPPORT_CONTACT`
or `BELAY_OPERATOR`. Go through this list before you send the first invitation.

| Setting                 | On `/privacy`                    | On `/join`                                                                  | On the report sheet                               |
| ----------------------- | -------------------------------- | --------------------------------------------------------------------------- | ------------------------------------------------- |
| `BELAY_OPERATOR_NAME`   | the controller of the data       | who hosts the instance                                                      | nothing                                           |
| `BELAY_OPERATOR`        | who runs the instance, as a link | where to ask for an invitation, and for help when no support contact is set | the e-mail choice, when no support contact is set |
| `BELAY_PRIVACY_CONTACT` | where to ask about personal data | nothing                                                                     | nothing                                           |
| `BELAY_SUPPORT_CONTACT` | where to ask for help            | where to ask for an invitation, and for help                                | the e-mail choice                                 |
| `BELAY_DATA_LOCATION`   | where the data is kept           | where the data is kept                                                      | nothing                                           |
| `BELAY_BACKUP_DAYS`     | how long backups are kept        | how long backups are kept                                                   | nothing                                           |

Then:

- **Close sign-in to strangers.** Anyone your provider lets in can sign in.
  Set `OIDC_REQUIRED_ROLE` and give that role only to the people you invite,
  or close sign-ups at the provider.
- **Keep the server's logs as long as your backups.** A restored backup brings
  back a deleted account; the `account deleted: <id> at <iso time>` lines are
  what lets you delete it again (see « Backups and deletions »). Keep them at
  least `BELAY_BACKUP_DAYS` days.
- **Send `https://<your-domain>/join`** to the people you invite. It says what
  Belay is, how to get an account, how to install the app, and what you as the
  host can see. It needs no sign-in.

## The operator's command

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

## Backups and deletions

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

## Upgrading PostgreSQL to a new major version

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

## Exercise loops (optional)

Belay can show a short looping video of each exercise. It ships none: the
operator of an instance provides them, and an instance without them simply
shows none.

- Put one file per exercise in a folder, named by the exercise's 4-digit
  library number (`0025.mp4`; the number after `ds:` in the library). MP4
  (H.264), square, a few hundred kilobytes at most; files over 8 MiB are
  refused.
- Mount the folder read-only and point `BELAY_MEDIA_DIR` at it (commented
  example in [`docker/compose.yaml`](../docker/compose.yaml) and
  [`.env.example`](../.env.example)). The files must be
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

## The phone apps

The iPhone, Apple Watch and Android apps point at any instance, with nothing
to set on it: see [the phone apps](phone-apps.md).

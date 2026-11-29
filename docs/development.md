# Development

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

## The README's pictures

Every screenshot and clip in the README comes from a script, so a screen that
changes never leaves an old picture behind:

```bash
pnpm demo:capture
```

It builds the web app, opens it on a demo account with invented data behind
the e2e suite's fake server, and writes the files into `docs/media/`. What it
captures, and the optional iPhone script, are in
[the media folder's notes](media/README.md).

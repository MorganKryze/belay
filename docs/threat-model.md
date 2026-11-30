# Threat model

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
- **The iPhone app in local mode** has no instance, no token and no session:
  its data stays in the app's container, reaches only the phone's own backup,
  and is gone when you erase it from Settings or remove the app, except what
  Belay wrote to Apple Health, which stays in Health.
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
  described under
  [backups and deletions](self-hosting.md#backups-and-deletions).
- **Minimal data**: from your identity provider, Belay keeps an identifier and a
  display name. Never your e-mail address.

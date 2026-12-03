# Changelog

What changes from one version of Belay to the next, newest first. The format
follows [Keep a Changelog](https://keepachangelog.com/en/1.1.0/), and versions
follow [Semantic Versioning](https://semver.org/). Each tag's GitHub Release
takes its notes from the section of its version here.

## Versioning

The instance and every app carry one version number. A `1.0.0-rc.N` tag is a
release candidate: its images get only that tag and its GitHub Release is a
pre-release. `1.0.0` comes once no blocking issue is open, and only a stable
version moves `1.0` and `latest`. A change to the sync contract or the data
format raises the major version.

## [Unreleased]

## [1.0.0] - Unreleased

The first stable version: the instance, the web app, the iPhone and Apple
Watch apps, and the Android app, tested on the emulator so far.

### Sync contract

1.0.0 speaks version 2 of the sync contract: update the instance and every app
the same day. Until both sides speak the same version, an app keeps what you
log on the device: nothing is sent or lost, and it catches up after the
update.

### Upgrading from 0.5.0-rc.N

Pull the `1.0.0` image and restart: nothing beyond the migrations 0.5.0-rc.30
already applied.

### Added

- Accounts and their data: each instance serves its privacy notice, and an
  account agrees to it before anything is synced. The iPhone asks in a sheet
  that must be answered. Anyone can export their data, import it back through
  the same merge, and delete their account from Réglages, which erases every
  row of it and signs out its other devices.
- Local mode: the web, iPhone and Android apps can start with nothing sent to
  a server, and later attach this device's local data to an account, after a
  preview of what will be sent.
- A session's effort is synced, exported and imported like any other field,
  and the iPhone mirrors it to Health.
- The iPhone does what the web does: log a past session from the history,
  change the program's rhythm, propose a program's week, send the history to
  Health on request, and report a problem on GitHub or by mail.
- The operator's command rebinds or deletes an account by hand.

### Changed

- The sync contract is now version 2. An app on version 1 is told to update
  before it sends anything held, and an attach resumes only on an instance of
  the same contract version.
- Each sync request is cut to fit the server's limits.

### Fixed

- A second tap on « Enregistrer » or « Importer » no longer logs the session
  or writes the file twice.
- A session logged with no set is refused.
- Buttons and rows on the iPhone grow with the text size instead of being
  cut.
- « Historique envoyé » shows only once the history really went to Health.
- In local mode, a send held because the instance runs another contract
  version says which side needs the update.
- A tab no longer waits on its loader, or opens an empty account, when
  another tab erased that account.
- In a séance, the warm-up sets appear once set 1's load is entered, so they
  no longer push the next cell away mid-typing.
- Accueil never keeps its rows blank past 4 s on a first sync, and shows at
  once what the device already holds.
- The count of sessions sent to Health covers the days another account still
  holds in the asked history.
- The iPhone reads an imported file the way the web does.
- A tab on a local store that an attach erased goes on to the account that
  now holds its data, instead of reopening the erased store.
- Accueil no longer stays blank when a first sync never answers: its wait
  always ends after 4 s.
- Closing the app while local data finishes moving to an account no longer
  signs that account out later, nor writes weigh-ins to Health twice; a
  second tab resuming the same send never brings the local store back.
- A sign-in refused because the account lacks the instance's required role
  now says so, whatever account the browser still holds, and the server
  logs the refusal without naming the person.
- « Signaler un problème › Sur GitHub » opens the bug report template.
- At the largest text sizes, Réglages › Unités names « Poids » once.

## [0.5.0-rc.1] to [0.5.0-rc.34]

Release candidates before 1.0.0: their pull requests hold their history.

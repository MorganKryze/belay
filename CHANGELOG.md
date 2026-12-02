# Changelog

What changes from one version of Belay to the next, newest first. The format
follows [Keep a Changelog](https://keepachangelog.com/en/1.1.0/), and versions
follow [Semantic Versioning](https://semver.org/). Each tag's GitHub Release
takes its notes from the section of its version here.

## [Unreleased]

## [0.5.0] - Unreleased

The release candidates up to 0.5.0-rc.29 have no entry here: their pull
requests hold their history.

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

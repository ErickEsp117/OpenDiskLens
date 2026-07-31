# Changelog

All notable changes to this project are documented here.

The format is based on [Keep a Changelog](https://keepachangelog.com/en/1.1.0/), and this project adheres to
[Semantic Versioning](https://semver.org/spec/v2.0.0.html).

## [Unreleased]

### Changed

- **Renamed the project from DiskLens to OpenDiskLens** ahead of the open-source release. This covers the Swift
  modules (`OpenDiskLensCore`, `OpenDiskLensUI`, `OpenDiskLensApp`), the headless CLI (`opendisklens-scan`), the
  bundle identifier (`com.erickesp.opendisklens`), the app bundle, the diagnostic environment variables
  (`OPENDISKLENS_DIAG*`) and the development signing identity (`OpenDiskLens Dev`).

  **Upgrading from a DiskLens build:** the bundle identifier changed, so macOS treats this as a different
  application. Re-run `make cert` to create the renamed signing identity, and grant Full Disk Access to
  `OpenDiskLens.app` again. The old `DiskLens Dev` identity and the old Full Disk Access entry can be removed.

- `make test` now only passes the Command Line Tools framework flags when that directory actually exists, so the
  suite runs on machines with full Xcode — including CI — instead of failing on a missing search path.

### Added

- MIT license, contribution guide, security policy, code of conduct, issue and pull-request templates, and a GitHub
  Actions CI workflow that builds, tests, bundles and smoke-tests the CLI on macOS.
- `PRIVACY.md` — what the app can see with Full Disk Access, what it reads file contents for (duplicate hashing and
  thumbnails, both local), what it writes (nothing by default), how the elevated removal path is constrained, and
  the commands to verify each claim. Written because asking for the broadest file permission macOS grants and
  answering "trust me" is not good enough.
- `CLAUDE.md`, documenting the measured toolchain constraints and the safety invariants for AI agents working in
  the repository.
- `make screenshots` and `scripts/capture-screenshots.sh`, which regenerate the README images from the real running
  app.
- `OPENDISKLENS_DIAG_ROOT` and `OPENDISKLENS_DIAG_DELAY`, so a diagnostic run can target a folder other than
  `$HOME` and wait longer before capturing. The first exists because a full `$HOME` sweep photographs real personal
  filenames into images that would then live permanently in a public git history; the second because the
  Applications pane builds its inventory after the scan finishes and was being captured mid-spinner.

## [0.1.0]

First working version, developed as DiskLens. All nine milestones complete plus a hardening pass; 60 tests in 8
suites; no third-party dependencies.

### Added

- `getattrlistbulk` scan engine, parallel across dedicated threads, with totals that match `du -sk` byte for byte.
  Measured on Apple Silicon / APFS: 1,389,396 files / 196.75 GB in 17.3 s (80,125 files/s).
- Sunburst chart, size-ordered explorer with breadcrumb navigation, and an `NSOutlineView` tree.
- Smart lists: biggest files, grouping by kind, and duplicate detection.
- Volume accounting, which reports the space a file walk cannot see (purgeable, unreadable) as named rows rather
  than folding it into a total.
- Trash-first removal with a staging queue and real undo. Nothing is ever unlinked.
- Application inventory and uninstaller with confidence-tiered leftovers. Name-only matches are shown with their
  size but never pre-selected.
- Elevated removal of root-owned leftovers, restricted to allowlisted parents re-verified after canonicalization.
- Full Disk Access gate, and a stable self-signed development identity (`make cert`) so the grant survives rebuilds.
- Headless CLI for verifying totals against `du(1)` and a self-test that exercises delete and undo on real files.

### Fixed

- Scan deadlock: `scan()` blocked its caller while dispatching workers to the same libdispatch pool, starving it.
  Now runs on dedicated threads.
- Crash on launch from a re-entrant `setFrame` inside `didResizeNotification`.
- Window sizing: a `Table`'s ideal height is roughly `rowCount × rowHeight`, which made the window 1710×2636 on a
  985 pt screen and looked like an empty, broken UI.
- A missing path was reported as "unreadable — Full Disk Access?", sending users to grant sweeping permissions for
  a path that never existed.
- Scanning a file reported 0 bytes; files under 1 KB displayed as "0 KB".
- `--top 5` with no path scanned a folder named "5".
- Every CLI failure exited 0.

[Unreleased]: https://github.com/ErickEsp117/OpenDiskLens/compare/v0.1.0...HEAD
[0.1.0]: https://github.com/ErickEsp117/OpenDiskLens/releases/tag/v0.1.0

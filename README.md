<div align="center">

# OpenDiskLens

**Deep disk-space analyzer and app uninstaller for macOS.**

Answers the question Finder refuses to — *where did my storage actually go* — and lets you act on the answer:
directly, safely, and reversibly.

[![CI](https://github.com/ErickEsp117/OpenDiskLens/actions/workflows/ci.yml/badge.svg)](https://github.com/ErickEsp117/OpenDiskLens/actions/workflows/ci.yml)
[![License: MIT](https://img.shields.io/badge/License-MIT-yellow.svg)](LICENSE)
![Platform: macOS 14+](https://img.shields.io/badge/platform-macOS%2014%2B-lightgrey)
![Swift 6.2](https://img.shields.io/badge/Swift-6.2-orange)
![Dependencies: none](https://img.shields.io/badge/dependencies-none-brightgreen)

<img src="docs/screenshots/explorer.png" alt="OpenDiskLens explorer, showing a sunburst chart of a home folder beside a size-ordered table" width="100%">

</div>

---

## Why

Finder tells you a disk is full. It will not tell you that 15 GB of it is installers you already ran, that
`node_modules` is 7 GB across 56 folders, or that an app you deleted last year left 240 MB behind.

OpenDiskLens is native SwiftUI with **zero third-party dependencies**. It reads sizes **as they are on disk**,
counts hard-linked files once, and — the part most tools skip — **tells you what it could not read** instead of
quietly folding it into a total.

It moves things to the Trash. Never anything else.

> The engine is allowed to be wrong about a size. It is never allowed to be wrong about a deletion.

**It asks for Full Disk Access, so it owes you an explanation.** Nothing leaves your machine — there is no
networking code in the app at all, no telemetry, and no third-party dependencies. It writes nothing to your disk by
default. [`PRIVACY.md`](PRIVACY.md) spells out what it can see, what it does with it, and the commands to verify
every one of those claims yourself.

## What it does

| | |
|---|---|
| **Explorer** | Sunburst chart plus a size-ordered table and breadcrumb navigation. Click a ring to descend. |
| **Biggest Files** | Every large file, with when it was last read — so "I have not opened this in a year" is a filter, not a guess. |
| **By Kind** | Disk images, code, video, archives, caches. Sizes and counts per category. |
| **Applications** | App inventory with everything each one leaves behind, in confidence tiers. |
| **Removal Queue** | Stage across folders, see the total you agreed to, then move it all to the Trash — with real undo. |

### Screenshots

| Biggest files | By kind |
|:--:|:--:|
| <img src="docs/screenshots/biggest.png" alt="Biggest files pane listing installers and disk images by size, with a last-read column"> | <img src="docs/screenshots/kind.png" alt="By kind pane showing size and file count per category"> |

<div align="center">
<img src="docs/screenshots/apps.png" alt="Applications pane listing installed apps by size, badged as running or electron" width="85%">
</div>

<sub>Regenerate with `make screenshots`. The Biggest Files pane deliberately points at `/Applications` rather than a
home folder, so real personal filenames never end up in a public git history.</sub>

## Install

No Xcode required — Command Line Tools are enough. macOS 14+, Swift 6.2+.

```bash
git clone https://github.com/ErickEsp117/OpenDiskLens.git
cd OpenDiskLens
make cert        # once per machine — see below
make run-open
```

To keep it: `make install` copies the bundle to `/Applications`.

### Grant Full Disk Access

Without it, folders like Mail, Messages and your Photos library are unreadable — and OpenDiskLens will say so in a
banner rather than under-reporting silently. Grant it in **System Settings → Privacy & Security → Full Disk
Access**, adding `OpenDiskLens.app`.

### Why `make cert` matters

macOS keys the Full Disk Access grant to the app's **code signature**. Ad-hoc signing has no stable designated
requirement, so every rebuild looks like a brand-new program and the grant silently stops working — while System
Settings keeps showing the toggle ON. `make cert` creates one stable self-signed identity, so the grant is made
once and keeps working.

It reports `CSSMERR_TP_NOT_TRUSTED` and is absent from `security find-identity -v`. That is expected; `codesign`
uses it anyway. ([Why, in detail](docs/ENGINEERING-NOTES.md#why-the-signing-identity-is-not-a-detail).)

## Headless CLI

Every number below was verified with it:

```bash
swift build -c release
.build/release/opendisklens-scan ~ --all --top 10
.build/release/opendisklens-scan --apps Postman      # read-only uninstall dry run
.build/release/opendisklens-scan --selftest-trash    # delete + undo on real files
```

A dry run against a real app — the last line is the design working:

```
Uninstall Postman 12.9.4
  [app]           345.4 MB  /Applications/Postman.app
  [Exact match]      82 KB  ~/Library/HTTPStorages/com.postmanlabs.mac
  [Exact match]      82 KB  ~/Library/Caches/com.postmanlabs.mac
  [Exact match]       4 KB  ~/Library/Preferences/com.postmanlabs.mac.plist
  [Same developer]   16 KB  ~/Library/Caches/com.postmanlabs.mac.ShipIt
  total: 345.6 MB
  not selected (shown for review):
    [Name only — check before removing] 242.4 MB  ~/Library/Application Support/Postman
```

The single biggest leftover matches only by *name*, so it is shown with its size but **never pre-ticked**. Tools
that auto-tick name matches are how an uninstaller eventually deletes the wrong 242 MB.

## Performance

Measured on Apple Silicon, macOS 26.1, APFS. Scanning `$HOME`: **1,389,396 files / 1,671,858 nodes / 196.75 GB**.

| | serial (`--workers 1`) | parallel (`--workers 6`) |
|---|---|---|
| wall time | 46.5 s | **17.3 s** |
| throughput | 29,857 files/s | **80,125 files/s** |
| peak RSS | 553 MB | 633 MB |
| tree in memory | 142 MB (~85 bytes/node) | same |

**Accuracy:** on `~/Downloads` (171,584 files) the engine reports **23,577,120,768 bytes** — byte-for-byte what
`du -sk` reports, across three parallel runs and one serial run. A regression test asserts parallel ≡ serial,
including a hard link deliberately spanning two work units.

### What it found on one real machine

Roughly **52 GB of recoverable space** that Finder gives you no way to see:

| | |
|---|---|
| Installers & disk images left in Downloads/Desktop | 15.3 GB (78 items) |
| Android SDK & emulator images | 12.5 GB |
| User caches | 10.7 GB |
| `node_modules` folders | 7.2 GB (56 of them) |
| Ollama models | 6.6 GB |
| Gradle / Maven caches | 5.7 GB |
| npm / yarn / pnpm caches | 4.8 GB |

Plus 24.7 GB purgeable and 139 folders unreadable without Full Disk Access — both reported as named rows. Risk
labels are per category and honest: iOS device backups and Docker's VM disk are marked **risky** with the reason
spelled out, because for a lost phone or an unnamed Docker volume that data is the only copy.

## Safety invariants

1. Never `unlink`, `removeItem`, or `rm -rf`. Every deletion goes to the Trash and is reversible.
2. Protection verdicts are computed on **canonicalized** paths (`realpath`), never on the path as written.
3. `.blocked` derives from real `st_flags`: `SF_RESTRICTED`, `SF_NOUNLINK`, `SF_IMMUTABLE`, `UF_IMMUTABLE`,
   `UF_DATAVAULT`.
4. Low-confidence uninstall leftovers are never pre-checked.
5. Never cross a volume or mount without explicit consent; never touch `autofs`/network mounts by default.
6. Never open or preview an `SF_DATALESS` file — it would materialize gigabytes of cloud downloads.
7. Never touch `/System`, SIP paths, or another user's home.
8. A running app cannot be uninstalled until it is quit.
9. Test fixtures always live under `temporaryDirectory` with a UUID root, asserted by a shared helper.
10. The admin-privileged path accepts only allowlisted parents, re-verified *after* canonicalization.

## Architecture

| Module | Role |
|---|---|
| `OpenDiskLensCore` | Scan / clean / uninstall engines. Pure Foundation, **not** MainActor-isolated. |
| `OpenDiskLensUI` | All SwiftUI, `.defaultIsolation(MainActor.self)`. |
| `OpenDiskLensApp` | One-file executable shim. No `@main`. |
| `opendisklens-scan` | Headless CLI whose totals can be diffed against `du(1)`. |

`OpenDiskLensCore` runs on **dedicated threads, never the cooperative pool** — `getattrlistbulk` is a blocking
syscall, and dispatching workers onto the same pool the caller is blocked on starves it. That bug happened once
already; the story is in the engineering notes.

## Build

```bash
make bundle      # compile + assemble + sign build/OpenDiskLens.app
make run         # launch from the terminal (inherits its Full Disk Access — fast dev loop)
make run-open    # launch via LaunchServices — the REAL permission path
make test        # swift-testing suite — 91 tests, 11 suites
make verify      # signature check + size budget (2.9 MB against a 15 MB budget)
make screenshots # regenerate docs/screenshots/
```

`make run` inherits the terminal's Full Disk Access and therefore **hides permission bugs**. A UI change is only
done after `make run-open`.

Further reading: **[`docs/ENGINEERING-NOTES.md`](docs/ENGINEERING-NOTES.md)** — building a SwiftUI app with no
Xcode, and the bug investigations behind several decisions above. [`CLAUDE.md`](CLAUDE.md) is the same material
condensed for AI agents.

## Explicitly out of scope

RAM cleaners, maintenance scripts, antimalware, permanent/secure delete, emptying the Trash on your behalf, and any
"one-click smart cleanup". **This list is a standing contract, not a backlog.**

## Privacy and security

- [`PRIVACY.md`](PRIVACY.md) — what the app can see, what it does with it, and how to verify that yourself.
- [`SECURITY.md`](SECURITY.md) — reporting a vulnerability, privately.

## Contributing

See [`CONTRIBUTING.md`](CONTRIBUTING.md). Security issues go through [`SECURITY.md`](SECURITY.md) — privately,
not as a public issue.

## License

[MIT](LICENSE) © 2026 Erick Espinoza

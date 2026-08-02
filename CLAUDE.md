# CLAUDE.md

Guidance for Claude Code (and any other agent) working in this repository.

## What this is

**OpenDiskLens** — a deep disk-space analyzer and app uninstaller for macOS. Native SwiftUI, zero third-party
dependencies. It answers "where did my storage actually go" and lets the user act on the answer, reversibly.

## Commands

```bash
make bundle      # compile + assemble + sign build/OpenDiskLens.app
make run         # launch from the terminal (inherits the terminal's Full Disk Access — fast dev loop)
make run-open    # launch via LaunchServices — the REAL permission path, mandatory gate before calling a UI change done
make test        # swift-testing suite (66 tests, 9 suites)
make verify      # signature check + bundle size budget
make cert        # once per machine: stable self-signed identity so the FDA grant survives rebuilds
make screenshots # regenerate docs/screenshots/ from the running app
```

Never claim a UI change works after `make run` alone. `make run` inherits the terminal's Full Disk Access and
therefore hides permission bugs; `make run-open` exercises the app's own grant, which is what a user gets.

## Toolchain constraints — verified here, do not re-litigate

This project is developed on a Mac with **no Xcode**, only `/Library/Developer/CommandLineTools`. Every constraint
below was measured, not assumed. Each costs an afternoon if rediscovered the hard way.

- **`xcodebuild` and `.xcodeproj` do not exist.** The `.app` is assembled by hand in `scripts/bundle.sh` around a
  SwiftPM executable.
- **`actool` is a non-functional shim.** Asset catalogs and `Assets.car` are unreachable, so `CFBundleIconName` and
  the macOS 26 layered icon are out. The icon is a flat `.icns` built with `sips` + `iconutil`, referenced by
  `CFBundleIconFile`. Source art must be **full-bleed square with no self-drawn squircle** — Tahoe masks it.
- **`XCTest.framework` does not exist.** `swift-testing` does, but it ships outside the default search paths and
  needs `-F`, `-Xlinker -F` **and** `-rpath` pointing at
  `/Library/Developer/CommandLineTools/Library/Developer/Frameworks`. All three are baked into the `Makefile`.
- **Never `import Foundation` in a file that imports `Testing`.** `_Testing_Foundation.framework` ships with an
  **empty** `Modules` directory, so the cross-import overlay fails and the whole test module refuses to compile.
  Foundation types arrive transitively through `OpenDiskLensCore`.
- **No `@main` anywhere.** `Sources/OpenDiskLensApp/main.swift` is a single file calling
  `OpenDiskLensRootApp.main()` directly, so the build never depends on SwiftPM injecting `-parse-as-library`.
- **Sign last.** `codesign` seals `Info.plist` and `Resources/` into `_CodeSignature/CodeResources`. Touching either
  afterwards yields "a sealed resource is missing or invalid", which silently breaks the Full Disk Access grant.
- **Ad-hoc signing loses Full Disk Access on every rebuild.** TCC keys the grant to the code signature; ad-hoc has no
  stable designated requirement, so every build looks like a different program *while System Settings keeps showing
  the toggle ON*. Run `make cert` once.

## Architecture

| Module | Role |
|---|---|
| `OpenDiskLensCore` | Scan / clean / uninstall engines. Pure Foundation, **not** MainActor-isolated. |
| `OpenDiskLensUI` | All SwiftUI, `.defaultIsolation(MainActor.self)`. |
| `OpenDiskLensApp` | One-file executable shim. No `@main`. |
| `opendisklens-scan` | Headless CLI whose totals can be diffed against `du(1)`. |

`OpenDiskLensCore` runs on **dedicated `Thread`s, never the cooperative pool**. `getattrlistbulk` is a blocking
syscall; dispatching workers onto the same pool that the caller is blocked on starves it and the scan sits at 0% CPU
forever. This bug already happened once — see the README.

## Safety invariants — non-negotiable

> The engine is allowed to be wrong about a size. It is never allowed to be wrong about a deletion.

1. Never `unlink`, `removeItem`, or `rm -rf`. Every deletion goes to the Trash and is reversible.
2. Protection verdicts are computed on **canonicalized** paths (`realpath`), never on the path as written.
3. `.blocked` derives from real `st_flags`: `SF_RESTRICTED`, `SF_NOUNLINK`, `SF_IMMUTABLE`, `UF_IMMUTABLE`,
   `UF_DATAVAULT`.
4. Low-confidence uninstall leftovers are **never** pre-checked.
5. Never cross a volume or mount without explicit consent; never touch `autofs`/network mounts by default.
6. Never open or preview an `SF_DATALESS` file — it would materialize gigabytes of cloud downloads.
7. Never touch `/System`, SIP paths, or another user's home.
8. A running app cannot be uninstalled until it is quit.
9. Test fixtures always live under `temporaryDirectory` with a UUID root, asserted by a shared helper.
10. The admin-privileged path accepts only allowlisted parents, re-verified *after* canonicalization.

Any change touching deletion, elevation, or path vetting needs a test that would fail without it.

## Conventions

- **Swift 6 language mode** everywhere, strict concurrency. No `@unchecked Sendable` without a written reason.
- **Comments explain why, not what.** The existing code documents measured findings and dead ends — match that
  density and tone. A comment recording "this approach was tried and did not work, here is the number" is valuable;
  a comment restating the line below it is not.
- **No third-party dependencies.** This is a deliberate product constraint, not an accident.
- **Numbers in docs are measured on real runs**, never estimated. If you cannot measure it, do not write it.

## Debugging the UI

`OPENDISKLENS_DIAG=1` dumps what the UI actually received (row counts, arc counts, names, sizes) to
`~/opendisklens-diag.txt` and writes a PNG of the app's own window to `~/opendisklens-window.png`.
`OPENDISKLENS_DIAG_PANE=explorer|biggest|kind|duplicates|developer|apps|volumes|queue` picks the pane.

Screenshots have lied here twice. `cacheDisplay` re-renders SwiftUI's layer-backed content badly — it showed tables
scrolled to the wrong place and materials as flat white. The window-server capture
(`CGWindowListCreateImage`) has the real composited pixels. An app capturing its *own* window needs no Screen
Recording grant. Likewise, `onAppear`-based geometry probes catch a transient layout pass; use
`onChange(of:initial:)`.

## Explicitly out of scope

RAM cleaners, maintenance scripts, antimalware, permanent/secure delete, emptying the Trash on the user's behalf, and
any "one-click smart cleanup". **This list is a standing contract, not a backlog.** Do not implement these even if
asked to make the app "more complete".

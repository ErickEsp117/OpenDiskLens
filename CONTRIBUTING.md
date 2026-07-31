# Contributing to OpenDiskLens

Thanks for your interest. This document is short on ceremony and specific about the two things that actually matter
here: the toolchain is unusual, and the safety rules are not negotiable.

## Before you start

Read [`CLAUDE.md`](CLAUDE.md). It is written for AI agents but it is the densest description of the project's
constraints, and every one of them was measured rather than assumed.

## Development setup

You need macOS 14 or later and a Swift 6.2 toolchain. **Xcode is not required** — the project is developed with
Command Line Tools only, and the build deliberately does not depend on `xcodebuild`, `.xcodeproj`, or asset catalogs.

```bash
git clone https://github.com/ErickEsp117/OpenDiskLens.git
cd OpenDiskLens
make cert        # once per machine — see below
make test
make run-open
```

### Why `make cert` is not optional

macOS keys the Full Disk Access grant to the app's **code signature**. Ad-hoc signing has no stable designated
requirement, so every rebuild looks like a brand-new program and the grant silently stops working — while System
Settings keeps showing the toggle ON. `make cert` creates one stable self-signed identity so the grant is made once
and keeps working. It reports `CSSMERR_TP_NOT_TRUSTED`; that is expected and harmless.

## Testing

```bash
make test
```

`XCTest` does not exist without Xcode, so the suite is **swift-testing** only. Two rules follow from that:

- Never `import Foundation` in a file that also imports `Testing`. The `_Testing_Foundation` cross-import overlay
  ships with an empty `Modules` directory and the whole test module stops compiling. Foundation types arrive
  transitively through `OpenDiskLensCore`.
- Test fixtures live under `temporaryDirectory` with a UUID root, asserted by the shared helper. A test that writes
  outside it will not be merged.

The headless CLI is the second half of the test story — it exists so totals can be diffed against `du(1)`:

```bash
swift build -c release
.build/release/opendisklens-scan ~/Downloads --top 10
.build/release/opendisklens-scan --selftest-trash     # exercises delete + undo on real files
```

## The rules that will get a PR rejected

> The engine is allowed to be wrong about a size. It is never allowed to be wrong about a deletion.

1. **Never `unlink`, `removeItem`, or `rm -rf`.** Every deletion goes to the Trash and is reversible.
2. **Vet canonicalized paths.** Protection verdicts are computed on `realpath` output, never on the path as written.
3. **Never pre-check a low-confidence uninstall leftover.** A name-only match is shown with its size and left
   unticked. Tools that auto-tick name matches are how an uninstaller eventually deletes the wrong 242 MB.
4. **Never touch `/System`, SIP paths, or another user's home.**
5. **Never materialize an `SF_DATALESS` file.** Opening or previewing one silently downloads gigabytes.
6. **No third-party dependencies.** This is a product constraint, not an oversight.

Any change touching deletion, elevation, or path vetting needs a test that fails without it.

## Out of scope — permanently

RAM cleaners, maintenance scripts, antimalware, permanent/secure delete, emptying the Trash on the user's behalf,
and any "one-click smart cleanup". This is a standing contract, not a backlog. PRs adding them will be closed.

## Style

- Swift 6 language mode, strict concurrency. No `@unchecked Sendable` without a written justification.
- **Comments explain why, not what.** Look at the existing code: it records measured findings and the dead ends that
  were ruled out. A comment saying "tried X, measured Y, that is why it is Z" is worth keeping. A comment restating
  the line below it is not.
- Numbers in docs and comments are **measured on real runs**. If you cannot measure it, do not write it.

## Pull requests

- Branch from `main`, one logical change per PR.
- `make test` and `make verify` must pass. CI runs both.
- If you changed the UI, say which of `make run` / `make run-open` you verified with. `make run` inherits the
  terminal's Full Disk Access and hides permission bugs, so UI changes are only "done" after `make run-open`.
- If you regenerated screenshots, **review each image for private filenames before committing**. `make screenshots`
  points the Biggest Files pane at `/Applications` for exactly this reason, and the Explorer breadcrumb shows your
  account name.
- If your change affects what the app reads, writes, sends, or deletes, update [`PRIVACY.md`](PRIVACY.md) in the
  same PR. Every claim in it is meant to be verifiable with the commands it lists.

## Reporting bugs

Open an issue with the macOS version, the hardware, and the smallest reproduction you can manage — a filesystem
layout that triggers the bug is worth more than a description of it. For anything where OpenDiskLens touched a file
it should not have, follow [`SECURITY.md`](SECURITY.md) instead and report it privately.

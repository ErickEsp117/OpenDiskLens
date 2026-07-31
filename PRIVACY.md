# Privacy, permissions and transparency

OpenDiskLens asks for **Full Disk Access** — the broadest file permission macOS grants. That is a lot to ask, and
"trust me" is not an answer. This document states exactly what the app can see, what it does with it, and what it
never does. **Every claim here is checkable**, and the last section shows you the commands.

## The short version

| | |
|---|---|
| What it can read | Every file on your disk, once you grant Full Disk Access |
| What leaves your machine | **Nothing.** There is no networking code in this app at all |
| Telemetry, analytics, crash reporting | **None.** No SDKs, no counters, no "anonymous usage data" |
| Accounts, sign-in, licence checks | None. There is nothing to sign in to |
| What it writes by default | **Nothing** — no preferences, no cache, no database |
| What it can delete | Only by moving to the Trash. It can always be undone |
| Third-party dependencies | **Zero.** Only Apple's own frameworks |

## Why it needs Full Disk Access

macOS protects some folders even from apps you launched yourself — Mail, Messages, Safari history, your Photos
library, other apps' containers. A tool whose entire job is *"account for every byte on this disk"* cannot do that
job with those folders invisible.

**Without the grant, OpenDiskLens still runs.** It reports what it could not read as named rows and shows a banner
saying so, rather than quietly reporting a smaller total and letting you think that is the truth. Under-reporting
silently would be the worse behaviour: you would go looking for space that the tool simply refused to tell you
about.

Full Disk Access is a read-and-write capability at the OS level. OpenDiskLens uses it to **read** metadata. What it
is allowed to *change* is constrained separately and much more tightly — see below.

## What it actually reads

**Metadata, for everything.** The scan uses `getattrlistbulk`, which returns names, sizes, on-disk allocation,
timestamps, inode numbers and `st_flags`. It does not open files to measure them. This is the whole scan.

**File contents, in exactly two cases** — both local, both on-demand:

1. **Duplicate detection**, when you use it. Files are hashed with SHA-256: first a cheap digest of the head and
   tail, and a full-file digest only for candidates that still look identical. Hashes are compared in memory and
   discarded when you close the app.
2. **Preview thumbnails**, when you select a file in the inspector. Rendered locally by Apple's
   `QLThumbnailGenerator`.

Thumbnails are **never** generated for a dataless file — one whose contents live in iCloud and are not on your disk.
Generating that preview would download the whole file, which is the opposite of what a disk tool is for. The guard
is one line in [`FileInspector.swift`](Sources/OpenDiskLensUI/Explorer/FileInspector.swift):

```swift
guard let d = details, !d.isDataless, !d.isDirectory, !d.isSymlink else { return }
```

## What leaves your machine

Nothing. This is not a policy — there is no code that could send anything.

The app contains no `URLSession`, no `Network.framework`, no sockets, no URLs. The signed binary does not link
`CFNetwork` or `Network.framework` at all, so it could not make a connection even if some dependency wanted to. It
declares no entitlements, including no `com.apple.security.network.client`.

There is no analytics SDK, no crash reporter, no update check, no licence server, and no account system.

## What it writes to your disk

By default, **nothing**. No `UserDefaults`, no preferences plist, no cache directory, no database. Close the app and
it has left no trace.

Two exceptions, both explicit:

- **Diagnostics**, only when you set `OPENDISKLENS_DIAG=1` yourself. It writes a text dump and a PNG of the app's
  own window to your **temp directory** — not your home folder, because a disk-cleaning tool that drops files into
  the folder it just asked you to tidy would show up in its own scan results.
- **The Trash**, when you ask it to remove something.

## How deletion works

> The engine is allowed to be wrong about a size. It is never allowed to be wrong about a deletion.

- Everything goes to the **Trash**. There is no `unlink`, no `removeItem`, no `rm -rf` anywhere in the codebase.
- Every removal is **reversible** — from the queue's undo, or from the Trash itself.
- OpenDiskLens **never empties your Trash**. That is deliberately out of scope, permanently.
- Nothing is ever removed without you selecting it. There is no "clean up automatically" button, by design.
- Uninstall leftovers that match an app only **by name** are shown with their size but **never pre-ticked**. You
  decide. Auto-ticking name matches is how an uninstaller eventually deletes the wrong 242 MB.
- `/System`, SIP-protected paths, other users' homes, and files carrying `SF_RESTRICTED`, `SF_NOUNLINK`,
  `SF_IMMUTABLE`, `UF_IMMUTABLE` or `UF_DATAVAULT` are refused.
- Every protection decision is made on the **canonicalized** path (`realpath`), so a symlink cannot be used to make
  the app judge one path and act on another.

## When it asks for your administrator password

Some leftovers are owned by `root`. Removing them needs elevation, so OpenDiskLens shows the standard macOS
password panel. **Your password goes to macOS, never to this app** — it is never seen, stored, or transmitted.

This is the most constrained code in the project, and it is worth being blunt about why. A proper privileged helper
(`SMAppService.daemon`) requires a Developer ID team identifier, which a self-signed build does not have. The only
route left is AppleScript's `do shell script … with administrator privileges`, which runs a **shell string as
root** — a command-injection risk if a filename ever reached it unescaped. Five rules contain that, in
[`AdminTrasher.swift`](Sources/OpenDiskLensCore/Clean/AdminTrasher.swift):

1. Only paths under a fixed **allowlist** of parent directories are eligible, checked **after** `realpath`, so a
   symlink cannot smuggle in a target from elsewhere.
2. Paths containing control characters, newlines or `..` are **refused outright** rather than escaped — nothing
   legitimate needs them.
3. The command is only ever **`/bin/mv`**. The word `rm` does not appear in that file. Even a total escaping
   failure could not destroy data; it could only move it.
4. The destination is always **your Trash**, so the action stays reversible.
5. Each path is quoted for the shell and then escaped again for AppleScript, in that order.

If you would rather never grant this, you do not have to. Declining only means root-owned leftovers stay where they
are, and the app tells you so instead of failing silently.

## Verify it yourself

Do not take the above on trust. From a clone of the repository:

**No networking code anywhere in the sources** — prints nothing:

```bash
grep -rniE "URLSession|import Network|NWConnection|CFSocket|getaddrinfo|https?://" Sources/
```

**The built binary does not even link a networking framework** — prints nothing:

```bash
make bundle
otool -L build/OpenDiskLens.app/Contents/MacOS/OpenDiskLens | grep -iE "network|CFNetwork"
```

**No entitlements at all**, including no network client. This one prints a single `Executable=…` line and then
stops — no `<dict>`, because there is no entitlements blob to print:

```bash
codesign -d --entitlements - build/OpenDiskLens.app
```

**No telemetry SDKs** — prints nothing:

```bash
grep -rniE "analytics|telemetry|crashlytics|sentry|mixpanel|amplitude" Sources/
```

**No destructive calls in the removal engine.** This one is worth running precisely because it is *not* silent —
it returns three hits, and all three are comments stating that these calls are absent. Read them and confirm there
is no fourth:

```bash
grep -rnE "\brm\b|unlink|removeItem" Sources/OpenDiskLensCore/Clean/
```

**Watch delete-and-undo happen on real files**, then verify they came back byte-identical at their original paths:

```bash
swift build -c release
.build/release/opendisklens-scan --selftest-trash
```

You can also confirm the app is silent on the network with Little Snitch, LuLu, or macOS's own firewall — it will
never appear, because it never asks.

## Screenshots and diagnostics

Worth knowing if you file a bug or send a screenshot: **the app displays your real filenames**, because that is its
job. A screenshot of the Biggest Files pane can contain the names of your documents, photos and chat databases.

- Check any diagnostic dump before pasting it into an issue.
- `make screenshots` deliberately points the Biggest Files pane at `/Applications` rather than your home folder, so
  the images committed to this repository contain no personal filenames. Use `OPENDISKLENS_DIAG_ROOT` to do the
  same for your own.

## Supply chain

OpenDiskLens has **zero third-party dependencies** — not a reduced set, zero. `Package.swift` declares no remote
packages, so there is no transitive dependency tree to audit and nothing that can be compromised upstream. It links
only Apple's own frameworks, all part of macOS.

Distributed builds are **built from source by you**. There is no installer, no package, no auto-update mechanism,
and nothing that phones home to check for one.

## Reporting a problem

If you find a case where OpenDiskLens touched a file it should not have, or where any statement in this document is
untrue, please report it privately — see [`SECURITY.md`](SECURITY.md). That is a security bug, not a feature
request.

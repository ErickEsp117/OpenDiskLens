# Engineering notes

The findings behind several of OpenDiskLens's decisions. Everything here was **measured on a real machine**, not
assumed. Each one costs an afternoon if it is rediscovered the hard way.

## Toolchain: building a SwiftUI app without Xcode

This project is developed on a Mac with **no Xcode**, only `/Library/Developer/CommandLineTools`. That turns out to
be enough for a complete native SwiftUI app, but almost every guide assumes otherwise.

| Constraint | Workaround |
|---|---|
| `xcodebuild` and `.xcodeproj` do not exist | SwiftPM plus manual `.app` assembly (`scripts/bundle.sh`) |
| `/usr/bin/actool` is a non-functional shim | No asset catalogs. Flat `.icns` via `sips` + `iconutil`, referenced by `CFBundleIconFile` |
| `XCTest.framework` does not exist | swift-testing only — and it needs `-F`, `-Xlinker -F` **and** `-rpath` |
| `_Testing_Foundation.framework` ships an empty `Modules/` | Never `import Foundation` in a file that imports `Testing` |
| No signing identities | Self-signed `OpenDiskLens Dev` certificate, or ad-hoc |

Details worth spelling out:

- **The icon.** macOS Tahoe force-masks every app icon into the system squircle, so the source art must be
  full-bleed square with **no self-drawn corner radius**. Drawing your own squircle gets it masked twice.
- **swift-testing's three flags.** `-F` so the compiler finds `Testing.swiftmodule`, `-Xlinker -F` so the linker
  resolves it, `-rpath` so dyld finds it at runtime. Miss the third and you get
  `Library not loaded: @rpath/Testing.framework` at run time rather than build time.
- **Sign last.** `codesign` seals `Info.plist` and `Resources/` into `_CodeSignature/CodeResources`. Touching
  either afterwards yields "a sealed resource is missing or invalid" — which silently breaks the Full Disk Access
  grant rather than failing loudly.
- **No `@main` anywhere.** `Sources/OpenDiskLensApp/main.swift` is a single file calling
  `OpenDiskLensRootApp.main()` directly, so the build never depends on SwiftPM deciding to inject
  `-parse-as-library`.

## Why the signing identity is not a detail

TCC keys the Full Disk Access grant to the app's code signature. Measured with `codesign -d --requirements -`:

| signed with | designated requirement | survives a rebuild? |
|---|---|---|
| `OpenDiskLens Dev` (self-signed) | `identifier "com.erickesp.opendisklens" and certificate leaf = H"ed5c…"` | **yes** — depends on bundle id + cert |
| ad-hoc (`-`) | `cdhash H"9e5a…"` | no — depends on the exact binary |

With ad-hoc signing, every recompile makes macOS see a brand-new program and the grant stops working — **while
System Settings keeps showing the toggle ON**, which is why this failure mode is so confusing. Verified by changing
a source file, rebuilding, and confirming the designated requirement was byte-identical.

A self-signed identity reports `CSSMERR_TP_NOT_TRUSTED` and is absent from `security find-identity -v`. That is
expected, and `codesign` uses it anyway. Trusting it would need an admin password and buy nothing, since no other
Mac will ever trust it.

## The UI-looked-broken investigation

The app once rendered as an almost-empty window: a single flat ring, blank table rows, no sidebar, no breadcrumb.
**Three separate defects were stacked on top of each other, and none was in the data layer** — a diagnostic dump
(`OPENDISKLENS_DIAG=1`) proved the engine was handing the UI 55 correctly-named children and 252 sunburst arcs the
whole time.

| Defect | Symptom | Cause |
|---|---|---|
| **Scan deadlock** | Scan sat at 0% CPU forever; window stuck on "Scanning…" | `scan()` blocks its caller while dispatching workers to the *same* libdispatch pool. Called from a pool thread, it starved. The CLI never hit it because there it runs on the main thread. Fixed with dedicated `Thread`s. |
| **Crash on launch** | `EXC_BREAKPOINT` in `-[_NSSplitViewItemViewWrapper updateConstraints]` | The window-clamp called `setFrame` from inside `didResizeNotification`, which AppKit posts *during* its constraint pass. Re-entrant layout throws. Fixed by deferring the resize one runloop turn. |
| **Content overflowed the window** | Sidebar empty, breadcrumb gone, table scrolled to its last row | SwiftUI sizes from children's *ideal* heights, and a `Table`'s ideal is `rowCount × rowHeight` — 2,636 pt on an 820 pt window, anchored to its bottom. Fixed with an explicit `idealHeight` on the scene plus a `GeometryReader` pinning the detail to the real available size. |

Two dead ends, both measured rather than assumed:

- `.windowResizability(.contentMinSize)` does nothing here, because for a `Table` the ideal height *is* its minimum.
- Swapping `HSplitView` for `HStack` changed nothing — the overflow came from ideal-height propagation, not from
  the split view.

### The window was three times taller than the screen

The concrete numbers: the **window was 1710×2636 on a 985 pt-tall screen**, with its origin at y = −1564, so only a
horizontal slice was ever visible. Nothing was actually missing.

A second, independent bug compounded it: a `.frame(minWidth:minHeight:)` on the `WindowGroup` root pinned the whole
hierarchy to exactly 900×560 and it never followed the window — adding `maxWidth`/`maxHeight` of `.infinity` did
not change it. The 900×560 box was then centred, so the sidebar's items, the breadcrumb, the table header and its
first rows all fell outside the visible area.

`MainWindow` now caps itself to `NSScreen.main.visibleFrame`. No window should ever be taller than the display it
opens on.

### Screenshots lied twice

Worth recording, because two "fixes" were made from wrong signals and both made things worse — including a square
`.frame` on the chart that created a width→height→width feedback loop.

- **`cacheDisplay` renders SwiftUI's layer-backed content badly.** It showed tables scrolled to the wrong place and
  materials as flat white. Switching to `CGWindowListCreateImage` of the app's own window gave real composited
  pixels. (An app capturing its *own* window needs no Screen Recording grant — which is also what makes
  `make screenshots` work unattended.)
- **`onAppear`-based geometry probes capture a transient layout pass.** `onChange(of:initial:)` was needed to see
  the final size.

## Hardening pass

Running the tool against deliberately awkward input found six real bugs, all fixed and covered by tests:

| Bug | Why it mattered |
|---|---|
| A **missing** path was reported as "unreadable — Full Disk Access?" | Sent the user to grant sweeping permissions for a path that never existed |
| Scanning a **file** reported 0 bytes | A 225-byte file read as empty; now reports 225 bytes logical / 4 KB on disk |
| `--top 5` with no path scanned a folder named **"5"** | Flag values were treated as the target path |
| Every failure exited **0** | No script could tell success from failure; now 1 for a bad target, 2 for usage |
| Any file **under 1 KB** displayed as "0 KB" | `ByteCountFormatter` had no `.useBytes`, so small files read as empty |
| Names with quotes, `;`, `$(…)` or emoji | Now covered by a round-trip test through the string table into the deletion path |

Delete and undo were also exercised end-to-end on real files in a real home directory — created by the tool,
trashed, restored byte-identically at their original paths, then cleaned up to the Trash:

```bash
.build/release/opendisklens-scan --selftest-trash
```

## Scan engine

The parallel walk is **latency-bound, not CPU-bound**. Between `--workers 1` and `--workers 6`, `sys` time barely
moves (11.0 s → 12.1 s) while wall time drops 2.7×. Metadata reads on APFS spend their time waiting, so a handful
of threads is what keeps the device queue busy — adding many more does not help.

Accuracy is asserted, not hoped for: on `~/Downloads` (171,584 files) the engine reports **23,577,120,768 bytes**,
byte-for-byte what `du -sk` reports, across three parallel runs and one serial run. A regression test asserts
parallel ≡ serial, including a hard link deliberately spanning two work units.

Memory: ~85 bytes per node, so a 1.67M-node tree costs about 142 MB.

## Diagnostics

`OPENDISKLENS_DIAG=1` dumps what the UI actually received — row counts, arc counts, names and sizes — plus a PNG of
the app's own window. Output goes to the **temp directory**, not `$HOME`: a disk-cleaning tool that drops stray
files into the very folder it asks you to tidy is absurd, and they showed up in its own scan results.

| Variable | Effect |
|---|---|
| `OPENDISKLENS_DIAG=1` | Enable; write `opendisklens-diag.txt`, `opendisklens-geo.txt`, `opendisklens-window.png` |
| `OPENDISKLENS_DIAG_PANE` | `explorer` \| `biggest` \| `kind` \| `apps` \| `queue` |
| `OPENDISKLENS_DIAG_ROOT` | Scan a folder other than `$HOME` |
| `OPENDISKLENS_DIAG_DELAY` | Seconds to wait before capturing (default 2) |

`OPENDISKLENS_DIAG_ROOT` exists for a privacy reason: a full `$HOME` sweep photographs real personal filenames —
chat databases, photos, documents — into images that would then live permanently in a public git history.
`make screenshots` therefore points the Biggest Files pane at `~/Downloads`.

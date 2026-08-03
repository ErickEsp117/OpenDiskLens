import SwiftUI
import AppKit
import Foundation
import OpenDiskLensCore

/// Dumps what the UI actually sees after a scan, to a file.
///
/// Only runs when `OPENDISKLENS_DIAG` is set, so it costs nothing in normal use. It
/// exists because "the chart looks wrong" is not a bug report you can act on —
/// this turns it into numbers: how many arcs the layout produced, how many rows
/// the table was handed, and what their names and sizes actually are.
enum Diagnostics {
    /// Diagnostics live in the temp directory, not the home folder.
    ///
    /// A disk-cleaning tool dropping stray files into the very directory it asks
    /// you to tidy is absurd — and they showed up in its own scan results.
    static let outputDirectory = NSTemporaryDirectory()
        .trimmingCharacters(in: CharacterSet(charactersIn: "/"))
        .isEmpty ? "/tmp" : String(NSTemporaryDirectory().dropLast())

    static var isEnabled: Bool {
        ProcessInfo.processInfo.environment["OPENDISKLENS_DIAG"] != nil
    }

    /// Appends a one-line geometry observation, so layout can be measured rather
    /// than guessed at from screenshots.
    static func note(_ line: String) {
        guard isEnabled else { return }
        let path = Self.outputDirectory + "/opendisklens-geo.txt"
        let entry = line + "\n"
        if let handle = FileHandle(forWritingAtPath: path) {
            handle.seekToEndOfFile()
            handle.write(Data(entry.utf8))
            try? handle.close()
        } else {
            try? entry.write(toFile: path, atomically: true, encoding: .utf8)
        }
    }

    /// What a diagnostic run should scan, from `OPENDISKLENS_DIAG_ROOT`.
    ///
    /// Defaults to the home folder. Overriding it is what makes the README
    /// screenshots publishable: a full `$HOME` sweep surfaces real personal
    /// filenames — chat databases, photos, documents — straight into a picture
    /// that then lives forever in a public git history.
    static var scanRoot: String {
        ProcessInfo.processInfo.environment["OPENDISKLENS_DIAG_ROOT"]
            .map { ($0 as NSString).expandingTildeInPath }
            ?? NSHomeDirectory()
    }

    /// How long to wait after the scan before capturing, from
    /// `OPENDISKLENS_DIAG_DELAY` (seconds, default 2).
    ///
    /// Two seconds is enough for the panes that render straight from the scan
    /// result, but the Applications pane builds its inventory afterwards and
    /// was being photographed mid-spinner.
    static var captureDelay: Double {
        ProcessInfo.processInfo.environment["OPENDISKLENS_DIAG_DELAY"]
            .flatMap(Double.init) ?? 2.0
    }

    /// Which pane a diagnostic run should open, from `OPENDISKLENS_DIAG_PANE`.
    static var requestedPane: Pane? {
        switch ProcessInfo.processInfo.environment["OPENDISKLENS_DIAG_PANE"] {
        case "explorer": .explorer
        case "biggest": .biggestFiles
        case "kind": .byKind
        case "duplicates": .duplicates
        case "developer": .developer
        case "apps": .apps
        case "volumes": .volumes
        case "queue": .queue
        default: nil
        }
    }

    static func dump(result: ScanResult, location: [Int32], currentNode: Int32) {
        guard isEnabled else { return }
        let arena = result.arena
        var out: [String] = []

        out.append("=== full disk access ===")
        out.append("status           \(FullDiskAccess().status())")
        for path in FullDiskAccess.probePaths {
            out.append("  \(FullDiskAccess.probe(path))  \(path)")
        }
        out.append("")
        out.append("=== scan ===")
        out.append("root path        \(result.rootPath)")
        out.append("root status      \(result.rootStatus)")
        out.append("arena nodes      \(arena.count)")
        out.append("total on disk    \(ByteFormat.string(result.totalOnDisk)) (\(result.totalOnDisk))")
        out.append("total files      \(result.totalFiles)")
        out.append("denied           \(result.deniedPaths.count)")

        out.append("")
        out.append("=== navigation ===")
        out.append("location stack   \(location)")
        out.append("currentNode      \(currentNode)")
        out.append("node 0 on disk   \(ByteFormat.string(arena.onDisk(0)))")
        out.append("current on disk  \(ByteFormat.string(arena.onDisk(currentNode)))")
        out.append("node 0 children  \(arena.children(0).count)")
        out.append("current children \(arena.children(currentNode).count)")

        out.append("")
        out.append("=== what the table is handed (current node) ===")
        let kids = arena.children(currentNode).sorted { arena.onDisk($0) > arena.onDisk($1) }
        out.append("row count        \(kids.count)")
        for kid in kids.prefix(12) {
            let name = arena.name(kid)
            out.append("  [\(kid)] name=\(name.isEmpty ? "<EMPTY>" : "\"\(name)\"")"
                       + "  size=\(ByteFormat.string(arena.onDisk(kid)))"
                       + "  dir=\(arena.isDirectory(kid))")
        }

        out.append("")
        out.append("=== what the sunburst is handed ===")
        let arcs = SunburstLayout().arcs(arena: arena, root: currentNode)
        out.append("arc count        \(arcs.count)")
        var perRing: [Int: Int] = [:]
        for arc in arcs { perRing[arc.ring, default: 0] += 1 }
        out.append("arcs per ring    \(perRing.sorted { $0.key < $1.key }.map { "ring\($0.key)=\($0.value)" }.joined(separator: " "))")
        for arc in arcs.prefix(10) {
            out.append(String(format: "  ring%d %6.3f→%6.3f rad  %@  %@",
                              arc.ring, arc.start, arc.end,
                              ByteFormat.string(arc.bytes), arc.name))
        }

        // Capture the window itself, not a re-render: an offscreen ImageRenderer
        // pass would lay the views out at a different size and could easily look
        // fine while the real window does not.
        captureWindow()

        let text = out.joined(separator: "\n") + "\n"
        let path = ProcessInfo.processInfo.environment["OPENDISKLENS_DIAG"]!
        let target = path == "1"
            ? Self.outputDirectory + "/opendisklens-diag.txt"
            : path
        try? text.write(toFile: target, atomically: true, encoding: .utf8)
    }

    /// Writes a PNG of the app's own window to `~/opendisklens-window.png`.
    ///
    /// Uses the window-server capture rather than `cacheDisplay`. That matters:
    /// `cacheDisplay` re-renders the AppKit view hierarchy and reproduces
    /// SwiftUI's layer-backed content badly — it returned tables scrolled to the
    /// wrong place and materials as flat white, which is worse than no picture at
    /// all because it looks like evidence. The window server has the real
    /// composited pixels. An app capturing its *own* window needs no Screen
    /// Recording grant.
    ///
    /// Runs a beat later so SwiftUI has committed the post-scan layout.
    private static func captureWindow() {
        DispatchQueue.main.asyncAfter(deadline: .now() + captureDelay) {
            // Every visible window, not just the first: a sheet is its own window,
            // so capturing only the parent yields a dimmed background and no sheet.
            for (index, window) in NSApplication.shared.windows.filter({ $0.isVisible })
                .enumerated() {
                let id = CGWindowID(window.windowNumber)
                guard let image = CGWindowListCreateImage(
                    .null, .optionIncludingWindow, id, [.boundsIgnoreFraming, .bestResolution]),
                    image.width > 80, image.height > 80   // skip menu-bar strips
                else { continue }

                let rep = NSBitmapImageRep(cgImage: image)
                guard let data = rep.representation(using: .png, properties: [:]) else { continue }
                let suffix = index == 0 ? "" : "-\(index)"
                try? data.write(to: URL(
                    filePath: Self.outputDirectory + "/opendisklens-window\(suffix).png"))
            }
        }
    }
}

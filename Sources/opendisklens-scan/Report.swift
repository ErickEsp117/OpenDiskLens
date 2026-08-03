import Foundation
import OpenDiskLensCore

/// Extra report sections for the verification CLI, so every engine module can be
/// exercised and eyeballed without the UI in the way.
enum Report {

    static func categories(_ result: ScanResult) {
        let findings = Categories(result).findings()
        guard !findings.isEmpty else { return }
        print("")
        print("known junk:")
        let width = findings.map(\.category.title.count).max() ?? 0
        for finding in findings {
            let title = finding.category.title
                .padding(toLength: width, withPad: " ", startingAt: 0)
            let risk = switch finding.category.risk {
            case .safe: "safe"
            case .review: "check"
            case .risky: "RISKY"
            }
            print("  \(title)  \(pad(ByteFormat.string(finding.bytes), 10))  \(risk)"
                  + "  (\(finding.nodes.count) item\(finding.nodes.count == 1 ? "" : "s"))")
        }
    }

    static func smartLists(_ result: ScanResult, limit: Int) {
        let lists = SmartLists(result)

        let kinds = lists.byKind()
        if !kinds.isEmpty {
            print("")
            print("by kind:")
            let width = kinds.map(\.kind.title.count).max() ?? 0
            for kind in kinds where kind.bytes > 0 {
                let title = kind.kind.title.padding(toLength: width, withPad: " ", startingAt: 0)
                print("  \(title)  \(pad(ByteFormat.string(kind.bytes), 10))  \(kind.count) files")
            }
        }

        let biggest = lists.biggestFiles(limit: limit)
        if !biggest.isEmpty {
            print("")
            print("biggest files:")
            for entry in biggest {
                print("  \(pad(ByteFormat.string(entry.onDisk), 10))  \(shorten(entry.path))")
            }
        }

        let stale = lists.notAccessedIn(days: 365, limit: limit)
        if !stale.isEmpty {
            print("")
            print("large and not read in a year (atime is a hint, not proof):")
            for entry in stale {
                print("  \(pad(ByteFormat.string(entry.onDisk), 10))  \(shorten(entry.path))")
            }
        }
    }

    static func duplicates(_ result: ScanResult, limit: Int) {
        let groups = Duplicates().find(in: result)
        guard !groups.isEmpty else { return }
        let total = groups.reduce(Int64(0)) { $0 + $1.reclaimableBytes }
        print("")
        print("duplicates: \(groups.count) groups, \(ByteFormat.string(total)) reclaimable")
        for group in groups.prefix(limit) {
            print("  \(pad(ByteFormat.string(group.reclaimableBytes), 10))"
                  + "  \(group.paths.count) copies of \(ByteFormat.string(group.bytes))")
            for path in group.paths.prefix(3) { print("              \(shorten(path))") }
            if group.paths.count > 3 { print("              … \(group.paths.count - 3) more") }
        }
    }

    static func devArtifacts(_ result: ScanResult, limit: Int) {
        let dev = DevArtifacts(result)
        let projects = dev.projects()
        if !projects.isEmpty {
            let total = projects.reduce(Int64(0)) { $0 + $1.bytes }
            print("")
            print("developer artifacts: \(projects.count) projects, "
                  + "\(ByteFormat.string(total)) regenerable")
            for project in projects.prefix(limit) {
                // Age of the *source*, not of the artifact: an active project with
                // an old build is not an abandoned one.
                let age = project.sourceAgeInDays().map { "\($0)d since edited" }
                    ?? "age unknown"
                print("  \(pad(ByteFormat.string(project.bytes), 10))  "
                      + "\(shorten(project.path))  (\(age))")
                for artifact in project.artifacts {
                    print("              \(pad(ByteFormat.string(artifact.bytes), 10))"
                          + "  \(artifact.kind.directoryName)"
                          + "  [\(artifact.kind.tool), \(artifact.kind.cost.label)]")
                }
            }
        }

        let caches = dev.globalCaches()
        guard !caches.isEmpty else { return }
        print("")
        print("shared tool caches (every project pays when these go):")
        let width = caches.map(\.category.title.count).max() ?? 0
        for cache in caches {
            let title = cache.category.title.padding(toLength: width, withPad: " ", startingAt: 0)
            print("  \(title)  \(pad(ByteFormat.string(cache.bytes), 10))")
        }
    }

    static func volumes(_ result: ScanResult) {
        let accounting = VolumeAccounting()
        guard let breakdown = accounting.breakdown(for: result) else { return }
        print("")
        print("volume \(breakdown.mountPoint):")
        print("  capacity        \(ByteFormat.string(breakdown.totalBytes))")
        print("  used            \(ByteFormat.string(breakdown.usedBytes))")
        print("  free            \(ByteFormat.string(breakdown.freeBytes))")
        print("  where it went:")
        let width = breakdown.rows.map(\.title.count).max() ?? 0
        for row in breakdown.rows {
            let title = row.title.padding(toLength: width, withPad: " ", startingAt: 0)
            // A row whose size is genuinely unknown prints "unknown", not a
            // formatted zero — "Zero KB" would read as "nothing there".
            let size = row.bytes > 0 ? pad(ByteFormat.string(row.bytes), 10) : pad("unknown", 10)
            print("    \(title)  \(size)")
            if let note = row.note {
                for line in wrap(note, width: 72) {
                    print("    \(String(repeating: " ", count: width))  \(line)")
                }
            }
        }
    }

    // MARK: - Formatting

    private static func pad(_ s: String, _ width: Int) -> String {
        s.count >= width ? s : String(repeating: " ", count: width - s.count) + s
    }

    /// Greedy word wrap, so an explanatory note stays readable in a terminal.
    private static func wrap(_ text: String, width: Int) -> [String] {
        var lines: [String] = []
        var current = ""
        for word in text.split(separator: " ") {
            if current.isEmpty {
                current = String(word)
            } else if current.count + 1 + word.count <= width {
                current += " " + word
            } else {
                lines.append(current)
                current = String(word)
            }
        }
        if !current.isEmpty { lines.append(current) }
        return lines
    }

    /// Keeps long paths readable by collapsing the home directory.
    private static func shorten(_ path: String) -> String {
        let home = NSHomeDirectory()
        return path.hasPrefix(home) ? "~" + path.dropFirst(home.count) : path
    }
}

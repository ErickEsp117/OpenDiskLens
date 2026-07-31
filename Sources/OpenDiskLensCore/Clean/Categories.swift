import Foundation

/// How dangerous removing a category is.
public enum CleanRisk: Int, Sendable, Comparable, CaseIterable {
    /// Regenerated automatically. Worst case is a slower next launch.
    case safe = 0
    /// Recreated, but it costs you something real — a re-download, a rebuild.
    case review = 1
    /// May be the only copy of something. Never pre-selected.
    case risky = 2

    public static func < (a: Self, b: Self) -> Bool { a.rawValue < b.rawValue }

    public var label: String {
        switch self {
        case .safe: "Safe to remove"
        case .review: "Check first"
        case .risky: "Risky — may be the only copy"
        }
    }
}

/// A kind of known junk, with an honest account of the cost of deleting it.
public struct CleanCategory: Sendable, Identifiable, Hashable {
    public var id: String { title }
    public let title: String
    /// Paths relative to the home directory, or absolute when they start with "/".
    public let paths: [String]
    /// Directory *names* matched anywhere in the tree (e.g. `node_modules`).
    public let directoryNames: [String]
    /// Files of these kinds count, but only when they sit under `withinPaths`.
    ///
    /// Declared rather than special-cased in the matcher: a rule that lives in the
    /// catalog can be read, reviewed and tested like every other entry.
    public let fileKinds: [FileKind]
    /// Home-relative directories that `fileKinds` is restricted to.
    public let withinPaths: [String]
    public let risk: CleanRisk
    /// What the user loses. Written to be read aloud in a confirmation sheet.
    public let consequence: String
}

/// One category, measured against a real scan.
public struct CategoryFinding: Sendable, Identifiable {
    public var id: String { category.id }
    public let category: CleanCategory
    public let bytes: Int64
    /// Matching nodes, so the UI can stage them without a second walk.
    public let nodes: [Int32]
    public let paths: [String]
}

/// The catalog of known junk.
///
/// Every entry names a real consequence rather than a reassuring adjective. The
/// sizes in the doc comments were measured on the author's own machine, which is
/// also why the developer-tool entries are here at all: on a working developer's
/// Mac they dominate everything else.
public struct Categories: Sendable {

    public static let all: [CleanCategory] = [
        CleanCategory(
            title: "User caches",
            paths: ["Library/Caches"],
            directoryNames: [],
            fileKinds: [], withinPaths: [],
            risk: .review,
            consequence: "Apps rebuild these on next launch. Some will re-download "
                + "content, and a few store things like offline maps here."),

        CleanCategory(
            title: "Xcode derived data",
            paths: ["Library/Developer/Xcode/DerivedData"],
            directoryNames: [],
            fileKinds: [], withinPaths: [],
            risk: .safe,
            consequence: "Build products and indexes. Xcode regenerates them; your next "
                + "build is slower."),

        CleanCategory(
            title: "iOS device support",
            paths: ["Library/Developer/Xcode/iOS DeviceSupport",
                    "Library/Developer/Xcode/watchOS DeviceSupport"],
            directoryNames: [],
            fileKinds: [], withinPaths: [],
            risk: .safe,
            consequence: "Symbol caches per iOS version. Re-downloaded when you next "
                + "attach a device on that version."),

        CleanCategory(
            title: "Simulator devices",
            paths: ["Library/Developer/CoreSimulator/Devices",
                    "Library/Developer/CoreSimulator/Caches"],
            directoryNames: [],
            fileKinds: [], withinPaths: [],
            risk: .review,
            consequence: "Deletes simulator contents: installed apps, their data, and "
                + "anything you set up inside a simulator."),

        CleanCategory(
            title: "Android SDK & emulators",
            paths: [".android/avd", ".android/cache", "Library/Android/sdk/system-images"],
            directoryNames: [],
            fileKinds: [], withinPaths: [],
            risk: .review,
            consequence: "Emulator images and their state. Re-downloaded through Android "
                + "Studio; any data inside an emulator is gone."),

        CleanCategory(
            title: "Gradle & Maven caches",
            paths: [".gradle/caches", ".gradle/daemon", ".m2/repository"],
            directoryNames: [],
            fileKinds: [], withinPaths: [],
            risk: .safe,
            consequence: "Downloaded dependencies. Your next build re-fetches them."),

        CleanCategory(
            title: "npm / yarn / pnpm caches",
            paths: [".npm/_cacache", "Library/Caches/Yarn", "Library/pnpm/store",
                    ".yarn/cache", ".bun/install/cache"],
            directoryNames: [],
            fileKinds: [], withinPaths: [],
            risk: .safe,
            consequence: "Package tarballs. Re-downloaded on the next install."),

        CleanCategory(
            title: "node_modules folders",
            paths: [],
            directoryNames: ["node_modules"],
            fileKinds: [], withinPaths: [],
            risk: .review,
            consequence: "Restored by `npm install` in each project — but only if that "
                + "project still has a lockfile and network access."),

        CleanCategory(
            title: "Homebrew cache",
            paths: ["Library/Caches/Homebrew"],
            directoryNames: [],
            fileKinds: [], withinPaths: [],
            risk: .safe,
            consequence: "Downloaded bottles. `brew` re-fetches them when needed."),

        CleanCategory(
            title: "Ollama models",
            paths: [".ollama/models"],
            directoryNames: [],
            fileKinds: [], withinPaths: [],
            risk: .review,
            consequence: "Local LLM weights. Removing them means re-downloading many "
                + "gigabytes per model."),

        CleanCategory(
            title: "Docker data",
            paths: ["Library/Containers/com.docker.docker/Data/vms",
                    ".docker/desktop/vms"],
            directoryNames: [],
            fileKinds: [], withinPaths: [],
            risk: .risky,
            consequence: "The Docker VM disk: images, volumes, and any data your "
                + "containers stored. Named volumes are not backed up anywhere else."),

        CleanCategory(
            title: "iOS device backups",
            paths: ["Library/Application Support/MobileSync/Backup"],
            directoryNames: [],
            fileKinds: [], withinPaths: [],
            risk: .risky,
            consequence: "Local backups of iPhones and iPads. For a device that is lost, "
                + "broken, or not in iCloud, this is the only copy that exists."),

        CleanCategory(
            title: "Trash",
            paths: [".Trash"],
            directoryNames: [],
            fileKinds: [], withinPaths: [],
            risk: .review,
            consequence: "Emptying the Trash is permanent. OpenDiskLens will not do it for "
                + "you — open the Trash and empty it yourself."),

        CleanCategory(
            title: "Logs",
            paths: ["Library/Logs"],
            directoryNames: [],
            fileKinds: [], withinPaths: [],
            risk: .safe,
            consequence: "Diagnostic logs. Losing them only matters if you are "
                + "mid-way through debugging something."),

        CleanCategory(
            title: "Installers & disk images in Downloads",
            paths: [],
            directoryNames: [],
            fileKinds: [.diskImage, .archive], withinPaths: ["Downloads", "Desktop"],
            risk: .review,
            consequence: "Finished installers you are unlikely to need again. Check for "
                + "anything you cannot re-download."),
    ]

    let result: ScanResult
    public init(_ result: ScanResult) { self.result = result }

    /// Which categories are actually present, with real sizes from the scan.
    ///
    /// Uses the tree already in memory rather than re-walking: a second pass over
    /// the disk to measure what was just measured would double the wait for no new
    /// truth.
    public func findings() -> [CategoryFinding] {
        let arena = result.arena
        let root = Trasher.canonicalPath(result.rootPath)
        let home = Trasher.canonicalPath(NSHomeDirectory())

        // Absolute path -> node, for the path-based entries.
        var wanted: [String: (category: Int, node: Int32?)] = [:]
        for (index, category) in Self.all.enumerated() {
            for relative in category.paths {
                let absolute = relative.hasPrefix("/")
                    ? relative
                    : home + "/" + relative
                wanted[Trasher.canonicalPath(absolute)] = (index, nil)
            }
        }

        var byCategory = [Int: (bytes: Int64, nodes: [Int32], paths: [String])]()

        func add(_ index: Int, node: Int32, path: String, bytes: Int64) {
            var entry = byCategory[index] ?? (0, [], [])
            entry.bytes += bytes
            entry.nodes.append(node)
            entry.paths.append(path)
            byCategory[index] = entry
        }

        // One pass. Directory-name matches skip anything already inside a match, so
        // nested node_modules are not counted twice.
        var skipUnder: [Int32] = []

        for node in 0..<Int32(arena.count) where arena.isDirectory(node) {
            let path = node == 0 ? root : arena.path(node, root: result.rootPath)

            if let hit = wanted[path] {
                add(hit.category, node: node, path: path, bytes: arena.onDisk(node))
                skipUnder.append(node)
                continue
            }

            let name = arena.name(node)
            for (index, category) in Self.all.enumerated()
            where category.directoryNames.contains(name) {
                guard !isDescendant(node, of: skipUnder, arena: arena) else { continue }
                add(index, node: node, path: path, bytes: arena.onDisk(node))
                skipUnder.append(node)
                break
            }
        }

        // File-kind rules, restricted to their declared directories. Evaluated in
        // one pass over files, after the directory pass above.
        let kindRules: [(index: Int, kinds: Set<FileKind>, roots: [String])] =
            Self.all.enumerated().compactMap { index, category in
                guard !category.fileKinds.isEmpty else { return nil }
                let roots = category.withinPaths.map {
                    Trasher.canonicalPath($0.hasPrefix("/") ? $0 : home + "/" + $0) + "/"
                }
                return (index, Set(category.fileKinds), roots)
            }

        if !kindRules.isEmpty {
            for node in 1..<Int32(arena.count) where !arena.isDirectory(node) {
                let kind = FileKind(path: arena.name(node))
                guard kindRules.contains(where: { $0.kinds.contains(kind) }) else { continue }
                let path = arena.path(node, root: result.rootPath)
                for rule in kindRules where rule.kinds.contains(kind) {
                    guard rule.roots.contains(where: { path.hasPrefix($0) }) else { continue }
                    add(rule.index, node: node, path: path, bytes: arena.onDisk(node))
                    break
                }
            }
        }

        return byCategory.compactMap { index, entry in
            guard entry.bytes > 0 else { return nil }
            return CategoryFinding(category: Self.all[index], bytes: entry.bytes,
                                   nodes: entry.nodes, paths: entry.paths)
        }
        .sorted { $0.bytes > $1.bytes }
    }

    /// Walks parents to see whether `node` sits inside an already-counted match.
    private func isDescendant(_ node: Int32, of ancestors: [Int32], arena: NodeArena) -> Bool {
        guard !ancestors.isEmpty else { return false }
        var current = node
        while current > 0 {
            current = arena.parentIndex(current)
            if ancestors.contains(current) { return true }
        }
        return false
    }
}

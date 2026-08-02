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

/// Who a category is for.
///
/// Exists so the Developer pane can show developer junk without inventing a
/// second catalog that drifts from this one. Every entry declares it, and the
/// catalog test enforces that — an untagged entry would silently vanish from
/// both audiences.
public enum CleanAudience: Sendable, Hashable, CaseIterable {
    /// Produced by a toolchain: build outputs, package caches, SDKs.
    case developer
    /// Everyone accumulates these.
    case general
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
    public let audience: CleanAudience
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
            audience: .general,
            risk: .review,
            consequence: "Apps rebuild these on next launch. Some will re-download "
                + "content, and a few store things like offline maps here."),

        CleanCategory(
            title: "Xcode derived data",
            paths: ["Library/Developer/Xcode/DerivedData"],
            directoryNames: [],
            fileKinds: [], withinPaths: [],
            audience: .developer,
            risk: .safe,
            consequence: "Build products and indexes. Xcode regenerates them; your next "
                + "build is slower."),

        CleanCategory(
            title: "iOS device support",
            paths: ["Library/Developer/Xcode/iOS DeviceSupport",
                    "Library/Developer/Xcode/watchOS DeviceSupport"],
            directoryNames: [],
            fileKinds: [], withinPaths: [],
            audience: .developer,
            risk: .safe,
            consequence: "Symbol caches per iOS version. Re-downloaded when you next "
                + "attach a device on that version."),

        CleanCategory(
            title: "Simulator devices",
            paths: ["Library/Developer/CoreSimulator/Devices",
                    "Library/Developer/CoreSimulator/Caches"],
            directoryNames: [],
            fileKinds: [], withinPaths: [],
            audience: .developer,
            risk: .review,
            consequence: "Deletes simulator contents: installed apps, their data, and "
                + "anything you set up inside a simulator."),

        CleanCategory(
            title: "Android SDK & emulators",
            paths: [".android/avd", ".android/cache", "Library/Android/sdk/system-images"],
            directoryNames: [],
            fileKinds: [], withinPaths: [],
            audience: .developer,
            risk: .review,
            consequence: "Emulator images and their state. Re-downloaded through Android "
                + "Studio; any data inside an emulator is gone."),

        CleanCategory(
            title: "Gradle & Maven caches",
            paths: [".gradle/caches", ".gradle/daemon", ".m2/repository"],
            directoryNames: [],
            fileKinds: [], withinPaths: [],
            audience: .developer,
            risk: .safe,
            consequence: "Downloaded dependencies. Your next build re-fetches them."),

        CleanCategory(
            title: "npm / yarn / pnpm caches",
            paths: [".npm/_cacache", "Library/Caches/Yarn", "Library/pnpm/store",
                    ".yarn/cache", ".bun/install/cache"],
            directoryNames: [],
            fileKinds: [], withinPaths: [],
            audience: .developer,
            risk: .safe,
            consequence: "Package tarballs. Re-downloaded on the next install."),

        CleanCategory(
            title: "node_modules folders",
            paths: [],
            directoryNames: ["node_modules"],
            fileKinds: [], withinPaths: [],
            audience: .developer,
            risk: .review,
            consequence: "Restored by `npm install` in each project — but only if that "
                + "project still has a lockfile and network access."),

        CleanCategory(
            title: "Homebrew cache",
            paths: ["Library/Caches/Homebrew"],
            directoryNames: [],
            fileKinds: [], withinPaths: [],
            audience: .developer,
            risk: .safe,
            consequence: "Downloaded bottles. `brew` re-fetches them when needed."),

        CleanCategory(
            title: "CocoaPods cache",
            paths: ["Library/Caches/CocoaPods", ".cocoapods/repos"],
            directoryNames: [],
            fileKinds: [], withinPaths: [],
            audience: .developer,
            risk: .safe,
            consequence: "Downloaded pod sources and the spec repo. `pod install` "
                + "re-fetches them, which on a cold cache is a long clone."),

        CleanCategory(
            title: "pip cache",
            paths: ["Library/Caches/pip"],
            directoryNames: [],
            fileKinds: [], withinPaths: [],
            audience: .developer,
            risk: .safe,
            consequence: "Downloaded wheels. pip re-fetches them, and rebuilds any "
                + "package that has no wheel for your Python version."),

        CleanCategory(
            title: "Dart & Flutter package cache",
            paths: [".pub-cache"],
            directoryNames: [],
            fileKinds: [], withinPaths: [],
            audience: .developer,
            risk: .safe,
            consequence: "Downloaded pub packages shared by every Flutter project. "
                + "`pub get` re-fetches them on the next build."),

        CleanCategory(
            title: "Cargo registry",
            paths: [".cargo/registry"],
            directoryNames: [],
            fileKinds: [], withinPaths: [],
            audience: .developer,
            risk: .safe,
            consequence: "Downloaded crate sources shared by every Rust project. "
                + "`cargo build` re-fetches them."),

        CleanCategory(
            title: "Go module cache",
            paths: ["go/pkg/mod"],
            directoryNames: [],
            fileKinds: [], withinPaths: [],
            audience: .developer,
            risk: .safe,
            consequence: "Downloaded modules shared by every Go project. `go build` "
                + "re-fetches them. Note the cache is written read-only, so a manual "
                + "`rm -rf` fails where moving it to the Trash does not."),

        CleanCategory(
            title: "Ollama models",
            paths: [".ollama/models"],
            directoryNames: [],
            fileKinds: [], withinPaths: [],
            audience: .developer,
            risk: .review,
            consequence: "Local LLM weights. Removing them means re-downloading many "
                + "gigabytes per model."),

        CleanCategory(
            title: "Docker data",
            paths: ["Library/Containers/com.docker.docker/Data/vms",
                    ".docker/desktop/vms"],
            directoryNames: [],
            fileKinds: [], withinPaths: [],
            audience: .developer,
            risk: .risky,
            consequence: "The Docker VM disk: images, volumes, and any data your "
                + "containers stored. Named volumes are not backed up anywhere else."),

        CleanCategory(
            title: "iOS device backups",
            paths: ["Library/Application Support/MobileSync/Backup"],
            directoryNames: [],
            fileKinds: [], withinPaths: [],
            audience: .general,
            risk: .risky,
            consequence: "Local backups of iPhones and iPads. For a device that is lost, "
                + "broken, or not in iCloud, this is the only copy that exists."),

        CleanCategory(
            title: "Trash",
            paths: [".Trash"],
            directoryNames: [],
            fileKinds: [], withinPaths: [],
            audience: .general,
            risk: .review,
            consequence: "Emptying the Trash is permanent. OpenDiskLens will not do it for "
                + "you — open the Trash and empty it yourself."),

        CleanCategory(
            title: "Logs",
            paths: ["Library/Logs"],
            directoryNames: [],
            fileKinds: [], withinPaths: [],
            audience: .general,
            risk: .safe,
            consequence: "Diagnostic logs. Losing them only matters if you are "
                + "mid-way through debugging something."),

        CleanCategory(
            title: "Installers & disk images in Downloads",
            paths: [],
            directoryNames: [],
            fileKinds: [.diskImage, .archive], withinPaths: ["Downloads", "Desktop"],
            audience: .general,
            risk: .review,
            consequence: "Finished installers you are unlikely to need again. Check for "
                + "anything you cannot re-download."),
    ]

    let result: ScanResult
    /// The catalog to match against. Overridable so tests can pin nesting and
    /// path-rule behaviour to a fixture instead of to whatever happens to exist
    /// in the home directory of the machine running them.
    let catalog: [CleanCategory]

    public init(_ result: ScanResult) {
        self.init(result, catalog: Self.all)
    }

    init(_ result: ScanResult, catalog: [CleanCategory]) {
        self.result = result
        self.catalog = catalog
    }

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
        for (index, category) in catalog.enumerated() {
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

        // One pass. Every match skips anything already inside another match, so
        // nested node_modules are not counted twice.
        //
        // The guard applies to path rules as well as name rules, and that is not
        // symmetry for its own sake: the catalog genuinely nests. `Library/Caches`
        // contains `Library/Caches/Homebrew`, so counting both made the totals sum
        // to more than the disk holds — measured on a real ~/Library scan as
        // 10.55 GB of "User caches" that already included 2.09 GB of Homebrew and
        // 582 MB of npm. The outer entry wins because it is what a user would
        // actually remove.
        // A Set, not an array: the guard now runs on both branches, and a home
        // directory with hundreds of node_modules made the old linear `contains`
        // cost O(depth x matches) on every candidate.
        var skipUnder: Set<Int32> = []

        // Rebuilt from the *canonical* root, because `wanted` is keyed on canonical
        // paths. Passing `result.rootPath` here instead made every path rule miss
        // whenever the scan root was reached through a symlink — `/var/folders/…`
        // never matches a key spelled `/private/var/folders/…`, and the category
        // simply failed to appear rather than failing loudly.
        for node in 0..<Int32(arena.count) where arena.isDirectory(node) {
            let path = node == 0 ? root : arena.path(node, root: root)

            if let hit = wanted[path] {
                guard !isDescendant(node, of: skipUnder, arena: arena) else { continue }
                add(hit.category, node: node, path: path, bytes: arena.onDisk(node))
                skipUnder.insert(node)
                continue
            }

            let name = arena.name(node)
            for (index, category) in catalog.enumerated()
            where category.directoryNames.contains(name) {
                guard !isDescendant(node, of: skipUnder, arena: arena) else { continue }
                add(index, node: node, path: path, bytes: arena.onDisk(node))
                skipUnder.insert(node)
                break
            }
        }

        // File-kind rules, restricted to their declared directories. Evaluated in
        // one pass over files, after the directory pass above.
        let kindRules: [(index: Int, kinds: Set<FileKind>, roots: [String])] =
            catalog.enumerated().compactMap { index, category in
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
                // Canonical root, for the same reason as the directory pass above.
                let path = arena.path(node, root: root)
                for rule in kindRules where rule.kinds.contains(kind) {
                    guard rule.roots.contains(where: { path.hasPrefix($0) }) else { continue }
                    add(rule.index, node: node, path: path, bytes: arena.onDisk(node))
                    break
                }
            }
        }

        return byCategory.compactMap { index, entry in
            guard entry.bytes > 0 else { return nil }
            return CategoryFinding(category: catalog[index], bytes: entry.bytes,
                                   nodes: entry.nodes, paths: entry.paths)
        }
        .sorted { $0.bytes > $1.bytes }
    }

    /// Walks parents to see whether `node` sits inside an already-counted match.
    private func isDescendant(_ node: Int32, of ancestors: Set<Int32>, arena: NodeArena) -> Bool {
        guard !ancestors.isEmpty else { return false }
        var current = node
        while current > 0 {
            current = arena.parentIndex(current)
            if ancestors.contains(current) { return true }
        }
        return false
    }
}

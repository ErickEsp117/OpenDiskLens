import Foundation

/// What getting this back costs you.
///
/// Typed rather than left as prose in the view, because it is the actual decision
/// the user is making. "Rebuilds offline in a minute" and "re-downloads 600 MB on
/// hotel wifi" are both "regenerable", and treating them as the same thing is how
/// a cleaner ends up costing someone an afternoon.
public enum RegenerationCost: Sendable, Hashable {
    /// Rebuilt from source already on disk. No network.
    case rebuild
    /// Fetched again over the network, for this project only.
    case redownload
    /// Fetched again over the network, and every other project that shares the
    /// cache pays for it too.
    case sharedCache

    public var label: String {
        switch self {
        case .rebuild: "rebuilds offline"
        case .redownload: "needs re-download"
        case .sharedCache: "shared cache"
        }
    }

    public var needsNetwork: Bool { self != .rebuild }
}

/// One artifact convention: a directory name, plus the manifest that proves a
/// tool wrote it.
///
/// The manifest is the whole point. `build` is a name, not a proof — a folder
/// called `build` is only a Flutter or Gradle output if `pubspec.yaml` or
/// `build.gradle` sits next to it, and on this author's machine there are real
/// counter-examples of both kinds: a `public/build` of web assets with no
/// manifest at all, and a `build/` beside a `Package.swift` that SwiftPM did not
/// write, because SwiftPM writes `.build`.
///
/// So the manifest list must prove *this tool's* convention, never merely "this
/// is some project". That is why `Package.swift` appears under `.build` and not
/// under `build`.
public struct DevArtifactKind: Sendable, Hashable {
    public let directoryName: String
    /// Sibling files that prove the directory is regenerable. Empty only when the
    /// name alone is unambiguous.
    public let manifests: [String]
    public let tool: String
    public let cost: RegenerationCost
    /// What the user loses. Written to be read aloud in a confirmation sheet.
    public let consequence: String
}

/// One artifact directory found in a real scan.
public struct DevArtifact: Sendable, Identifiable, Hashable {
    public var id: String { path }
    public let kind: DevArtifactKind
    public let path: String
    public let node: Int32
    public let bytes: Int64
    /// When this artifact itself last changed — roughly, when you last built.
    public let lastBuilt: Date?
}

/// A project directory with regenerable artifacts inside it.
public struct DevProject: Sendable, Identifiable, Hashable {
    public var id: String { path }
    /// The directory holding the manifest. Never offered for removal itself.
    public let path: String
    public let name: String
    public let artifacts: [DevArtifact]
    public let bytes: Int64
    /// When the project's own source last changed, **excluding** its artifacts.
    ///
    /// The load-bearing figure. "When did I last build" is not the same question
    /// as "did I abandon this": a project edited yesterday whose `build/` is two
    /// months old is perfectly alive, and ranking by artifact age would file it
    /// next to the genuinely dead ones.
    public let sourceLastTouched: Date?

    /// Whole days since the source last changed. `nil` when no timestamp was
    /// reported — never silently rendered as "very old".
    public func sourceAgeInDays(now: Date = Date()) -> Int? {
        guard let sourceLastTouched else { return nil }
        return Int(now.timeIntervalSince(sourceLastTouched) / 86_400)
    }
}

/// Finds regenerable developer artifacts in a finished scan, grouped by project.
public struct DevArtifacts: Sendable {

    public static let kinds: [DevArtifactKind] = [
        DevArtifactKind(
            directoryName: "node_modules", manifests: ["package.json"], tool: "npm",
            cost: .redownload,
            consequence: "Restored by `npm install`, but only with a lockfile and a "
                + "network. Any package you patched by hand is gone."),

        DevArtifactKind(
            directoryName: ".next", manifests: ["package.json"], tool: "Next.js",
            cost: .rebuild,
            consequence: "Next.js build output and its cache. The next build is slower."),

        DevArtifactKind(
            directoryName: "dist", manifests: ["package.json"], tool: "npm",
            cost: .rebuild,
            consequence: "Bundled output. Rebuilt by your build script — unless this is "
                + "a published package whose dist you do not rebuild locally."),

        DevArtifactKind(
            directoryName: "target", manifests: ["Cargo.toml"], tool: "Cargo",
            cost: .rebuild,
            consequence: "Rust build output. `cargo build` recreates it; a cold rebuild "
                + "of a large workspace takes minutes."),

        // Flutter and Gradle both write `build/`. Neither `Package.swift` nor a bare
        // `package.json` proves it: SwiftPM writes `.build`, and a `build/` in a
        // Node project is usually hand-rolled output whose script we cannot see.
        DevArtifactKind(
            directoryName: "build",
            manifests: ["pubspec.yaml", "build.gradle", "build.gradle.kts", "gradlew"],
            tool: "Flutter / Gradle", cost: .rebuild,
            consequence: "Compiled output. Recreated by the next build, which will take "
                + "as long as a clean build always does."),

        DevArtifactKind(
            directoryName: ".dart_tool", manifests: ["pubspec.yaml"], tool: "Dart",
            cost: .rebuild,
            consequence: "Dart's per-project build state. Regenerated by the next "
                + "`pub get` or build."),

        DevArtifactKind(
            directoryName: ".build", manifests: ["Package.swift"], tool: "SwiftPM",
            cost: .rebuild,
            consequence: "SwiftPM build products. `swift build` recreates them, "
                + "recompiling every dependency from scratch."),

        DevArtifactKind(
            directoryName: "Pods", manifests: ["Podfile"], tool: "CocoaPods",
            cost: .redownload,
            consequence: "Downloaded pod sources. `pod install` restores them, but only "
                + "with a network and a Podfile.lock."),

        DevArtifactKind(
            directoryName: ".venv", manifests: ["requirements.txt", "pyproject.toml"],
            tool: "Python", cost: .redownload,
            consequence: "A virtualenv. Recreated from the requirements file — anything "
                + "you pip-installed ad hoc and never wrote down is lost."),

        DevArtifactKind(
            directoryName: "venv", manifests: ["requirements.txt", "pyproject.toml"],
            tool: "Python", cost: .redownload,
            consequence: "A virtualenv. Recreated from the requirements file — anything "
                + "you pip-installed ad hoc and never wrote down is lost."),

        // The one name unambiguous enough to need no manifest: nothing but CPython
        // creates a directory called `__pycache__`, and it holds only .pyc files.
        DevArtifactKind(
            directoryName: "__pycache__", manifests: [], tool: "Python",
            cost: .rebuild,
            consequence: "Compiled bytecode. Python rewrites it the next time the module "
                + "is imported."),
    ]

    let result: ScanResult
    /// Where application state lives. Overridable only so a test can point it at
    /// a fixture — production always passes the real `~/Library`, and a fixture
    /// may not write there (safety invariant 9).
    let appStateRoot: String

    public init(_ result: ScanResult) {
        self.init(result, appStateRoot: NSHomeDirectory() + "/Library")
    }

    init(_ result: ScanResult, appStateRoot: String) {
        self.result = result
        self.appStateRoot = appStateRoot
    }

    /// Projects with regenerable artifacts, largest first.
    ///
    /// Works from the tree already in memory. Nothing here touches the disk: a
    /// second walk to re-measure what was just measured would double the wait for
    /// no new truth.
    public func projects() -> [DevProject] {
        let arena = result.arena
        guard arena.count > 1 else { return [] }

        let subtreeModified = Self.subtreeModifiedTimes(arena)
        let byName = Dictionary(grouping: Self.kinds, by: \.directoryName)

        // project root node -> artifacts belonging to it.
        var byProject: [Int32: [DevArtifact]] = [:]
        var manifestMemo: [Int32: DirectoryFacts] = [:]
        // Artifacts nest: a node_modules inside a node_modules, a .dart_tool inside
        // a build. Only the outermost is offered, so the bytes are counted once and
        // the queue is never handed a path already covered by another.
        var claimed: Set<Int32> = []

        for node in 1..<Int32(arena.count) where arena.isDirectory(node) {
            guard let candidates = byName[arena.name(node)] else { continue }
            let parent = arena.parentIndex(node)
            guard parent >= 0 else { continue }
            guard !isDescendant(node, of: claimed, arena: arena) else { continue }

            // The proof. Without a manifest naming this tool's convention the
            // directory is not shown at all — not greyed out, not "for review".
            // We do not know what it is, so we do not offer it.
            guard let kind = candidates.first(where: { kind in
                kind.manifests.isEmpty || Self.hasManifest(kind.manifests, in: parent, arena: arena)
            }) else { continue }

            // No manifest anywhere above it means there is no project here, only a
            // directory that happens to hold a cache. Reporting its parent as a
            // "project" is how `site-packages/numpy/distutils` ends up listed as
            // one — measured: it turned a home scan into 273 projects, nearly all
            // of them 12 KB of `__pycache__` inside somebody else's package.
            guard let project = projectRoot(from: parent, arena: arena,
                                            memo: &manifestMemo) else { continue }
            claimed.insert(node)
            byProject[project, default: []].append(DevArtifact(
                kind: kind,
                path: arena.path(node, root: result.rootPath),
                node: node,
                bytes: arena.onDisk(node),
                lastBuilt: Self.date(subtreeModified[Int(node)])))
        }

        // `~/Library` is application state, never a place people keep projects.
        // Measured: without this, a home scan offered Discord's own bundled
        // modules under `Application Support/discord/app-0.0.403/modules`. They
        // carry a package.json, so they look like projects — but no `npm install`
        // of the user's puts them back, and removing them breaks the app.
        let appState = Trasher.canonicalPath(appStateRoot) + "/"

        return byProject.compactMap { project, artifacts -> DevProject? in
            let path = arena.path(project, root: result.rootPath)
            guard !Trasher.canonicalPath(path).hasPrefix(appState) else { return nil }
            let sorted = artifacts.sorted { $0.bytes > $1.bytes }
            return DevProject(
                path: path,
                // Never `arena.name(0)` — the engine stores the whole root path
                // there rather than a component.
                name: project == 0
                    ? (result.rootPath as NSString).lastPathComponent
                    : arena.name(project),
                artifacts: sorted,
                bytes: sorted.reduce(Int64(0)) { $0 + $1.bytes },
                sourceLastTouched: Self.date(
                    sourceModified(of: project, excluding: Set(sorted.map(\.node)),
                                   arena: arena)))
        }
        .sorted { $0.bytes > $1.bytes }
    }

    /// Global tool caches, from the shared catalog.
    ///
    /// Only the location-based developer entries. `node_modules` is a catalog
    /// entry too, but `projects()` already reports it per project with a date and
    /// a manifest behind it, and listing it twice would double the total the pane
    /// shows.
    public func globalCaches() -> [CategoryFinding] {
        Categories(result).findings().filter {
            $0.category.audience == .developer && !$0.category.paths.isEmpty
        }
    }

    // MARK: - Timestamps

    /// The newest mtime anywhere in each node's subtree.
    ///
    /// A directory's own mtime only moves when an entry is added, removed or
    /// renamed directly inside it — editing a file three levels down leaves it
    /// untouched. Asking "when did I last work on this" of the raw value would
    /// therefore call an actively-edited project stale.
    ///
    /// One reverse pass, children before parents, mirroring `NodeArena.aggregate`.
    /// No filesystem access.
    static func subtreeModifiedTimes(_ arena: NodeArena) -> [Int32] {
        var newest = [Int32](repeating: 0, count: arena.count)
        for node in 0..<Int32(arena.count) {
            newest[Int(node)] = arena.modifiedTime(node)
        }
        var node = Int32(arena.count) - 1
        while node > 0 {
            let parent = arena.parentIndex(node)
            if parent >= 0 {
                newest[Int(parent)] = max(newest[Int(parent)], newest[Int(node)])
            }
            node -= 1
        }
        return newest
    }

    /// The newest mtime in a project, ignoring its artifact directories.
    ///
    /// Cannot use the rolled-up value: that already absorbed the artifacts, and
    /// an `npm install` last week would make an abandoned project look alive.
    /// Walks the source tree instead, pruning each artifact subtree at its root —
    /// which is also why it is affordable, since the artifacts are the big part.
    ///
    /// Pruning has to happen at every depth, not just among direct children: a
    /// project root is the *outermost* manifest-holder, so its artifacts can sit
    /// several levels down (`PortikaApp/android/app/build`).
    private func sourceModified(of project: Int32, excluding artifacts: Set<Int32>,
                                arena: NodeArena) -> Int32 {
        // Node 0 is skipped because the engine zeroes the scan root's timestamps.
        var newest = project == 0 ? 0 : arena.modifiedTime(project)
        var stack: [Int32] = [project]
        while let node = stack.popLast() {
            for child in arena.children(node) where !artifacts.contains(child) {
                if Self.notEditing.contains(arena.name(child)) { continue }
                newest = max(newest, arena.modifiedTime(child))
                if arena.isDirectory(child) { stack.append(child) }
            }
        }
        return newest
    }

    /// Entries whose timestamps record something other than a person working.
    ///
    /// `.git` is not a nicety. Measured on this machine: `bidrush-mobile` has no
    /// file of any kind modified in the last five days and no source file touched
    /// in thirty, yet `.git/FETCH_HEAD` is two days old — an automatic fetch from
    /// an editor. Counting it called five abandoned projects "edited 2 days ago",
    /// which is precisely the judgement this pane exists to get right. A fetch is
    /// not work. `.DS_Store` is the same class of noise: Finder writes it when you
    /// merely look at a folder.
    static let notEditing: Set<String> = [".git", ".DS_Store"]

    /// 0 means the filesystem did not report a time. Excluded rather than shown as
    /// 1970 — the same rule `SmartLists` applies to atime.
    static func date(_ unixSeconds: Int32) -> Date? {
        unixSeconds > 0 ? Date(timeIntervalSince1970: TimeInterval(unixSeconds)) : nil
    }

    // MARK: - Project attribution

    /// What a directory's own entries say about it. Names only, never contents —
    /// opening a file to classify a folder would risk materializing a dataless
    /// one (safety invariant 6), and every question here is answerable from the
    /// names the scan already recorded.
    struct DirectoryFacts {
        var holdsManifest = false
        /// A `.git` entry, as a directory or as the file a worktree leaves.
        var isRepositoryRoot = false
    }

    /// Every manifest name in the catalog, for the "is this a project at all"
    /// question that project attribution asks of ancestors.
    static let allManifests: Set<String> = Set(kinds.flatMap(\.manifests))

    static func facts(of directory: Int32, arena: NodeArena,
                      memo: inout [Int32: DirectoryFacts]) -> DirectoryFacts {
        if let cached = memo[directory] { return cached }
        var found = DirectoryFacts()
        for child in arena.children(directory) {
            let name = arena.name(child)
            if name == ".git" { found.isRepositoryRoot = true; continue }
            // A *directory* named package.json proves nothing.
            if !arena.isDirectory(child), allManifests.contains(name) {
                found.holdsManifest = true
            }
        }
        memo[directory] = found
        return found
    }

    /// The directory a user would call "the project".
    ///
    /// The outermost ancestor still holding a manifest, never crossing out of a
    /// repository. Outermost, because `PortikaApp/android/app/build` is
    /// PortikaApp's output and not a project called "app" — measured on this
    /// machine, PortikaApp carries `pubspec.yaml` at its root and
    /// `build.gradle.kts` two levels below it. Bounded by `.git`, because one
    /// stray `package.json` sitting above a folder of checkouts would otherwise
    /// fold every repository on the disk into a single row.
    /// Returns nil when no ancestor holds a manifest at all: there is no project
    /// to attribute the artifact to, and inventing one from the nearest folder
    /// name is worse than staying quiet.
    ///
    /// Also nil when the walk is inside somebody else's dependency tree. Every
    /// npm package carries a `package.json`, so without this a scan of a home
    /// directory reports each one as a project of yours — measured, that was 134
    /// rows under 1 MB with names like `~/.cache/firebase/tools/lib/node_modules/rc`
    /// and `~/.pub-cache/hosted/pub.dev/build_runner_core-9.1.2`, drowning the
    /// dozen projects the user actually works on. A home scan went from 273
    /// projects to 16 while the total moved by 0.1%, which is what confirms the
    /// dropped rows were noise rather than bytes.
    ///
    /// The dotted-directory half of the rule is blunt and does cost something: a
    /// real `node_modules` nested inside a hidden build directory — this machine
    /// has one at `lucida/.output/server`, 15 MB — is no longer offered. That is
    /// the safe direction to be wrong in. This pane under-reporting an artifact
    /// costs the user disk space they can reclaim another way; over-reporting
    /// costs them something they cannot get back.
    private func projectRoot(from parent: Int32, arena: NodeArena,
                             memo: inout [Int32: DirectoryFacts]) -> Int32? {
        var best: Int32?
        var node = parent
        while node > 0 {
            let name = arena.name(node)
            // Inside an artifact (a package within node_modules), or inside a
            // tool's own dotted state directory (~/.cache, ~/.pub-cache).
            if Self.artifactNames.contains(name) || name.hasPrefix(".") { return nil }

            let found = Self.facts(of: node, arena: arena, memo: &memo)
            if found.holdsManifest { best = node }
            if found.isRepositoryRoot { break }
            node = arena.parentIndex(node)
        }
        return best
    }

    static let artifactNames: Set<String> = Set(kinds.map(\.directoryName))

    // MARK: - Matching

    /// Whether any of `manifests` sits directly inside `directory`.
    ///
    /// Scans the parent's children rather than stat-ing a guessed path: the scan
    /// already listed them, and a manifest that is a directory does not prove
    /// anything, so the file check matters.
    static func hasManifest(_ manifests: [String], in directory: Int32,
                            arena: NodeArena) -> Bool {
        for child in arena.children(directory) where !arena.isDirectory(child) {
            if manifests.contains(arena.name(child)) { return true }
        }
        return false
    }

    private func isDescendant(_ node: Int32, of ancestors: Set<Int32>,
                              arena: NodeArena) -> Bool {
        guard !ancestors.isEmpty else { return false }
        var current = node
        while current > 0 {
            current = arena.parentIndex(current)
            if ancestors.contains(current) { return true }
        }
        return false
    }
}

/// What the user has ticked in the Developer pane, and what it costs.
///
/// The arithmetic lives in Core rather than the view for the same reason
/// `DuplicateSelection` does: a confirmation total that no test ever sees is how
/// a tool ends up lying about a deletion.
public struct DevSelection: Sendable {
    public let projects: [DevProject]
    /// Ticked artifact paths, as spelled in `DevArtifact.path`.
    public let chosen: Set<String>

    public init(projects: [DevProject], chosen: Set<String>) {
        self.projects = projects
        self.chosen = chosen
    }

    public struct Summary: Sendable, Equatable {
        public var bytes: Int64 = 0
        public var count: Int = 0
        /// How many of the ticked artifacts cannot come back without a network.
        /// Surfaced because "regenerable" quietly assumes you are online.
        public var needingNetwork: Int = 0

        public init() {}
    }

    /// All three figures in one pass, so a view showing them does not walk every
    /// project three times per render.
    public func summary() -> Summary {
        var result = Summary()
        for project in projects {
            for artifact in project.artifacts where chosen.contains(artifact.path) {
                result.bytes += artifact.bytes
                result.count += 1
                if artifact.kind.cost.needsNetwork { result.needingNetwork += 1 }
            }
        }
        return result
    }

    public var removalItems: [RemovalItem] {
        // Computed, not assumed. Every rule in today's catalog is home-relative so
        // this is always false in practice — but a future `/usr/local` entry would
        // otherwise ship a queue that quietly claims it can delete without rights.
        let home = Trasher.canonicalPath(NSHomeDirectory()) + "/"
        return projects.flatMap { project in
            project.artifacts.filter { chosen.contains($0.path) }
                .map { artifact in
                    RemovalItem(
                        path: artifact.path, onDisk: artifact.bytes,
                        requiresAdmin: !Trasher.canonicalPath(artifact.path).hasPrefix(home))
                }
        }
    }

    /// Every artifact belonging to a project whose source has not changed in
    /// `days`.
    ///
    /// Offered as an explicit button, never as a default. A project whose source
    /// is newer than the threshold contributes nothing, and a project with no
    /// reported timestamp is left out rather than assumed old — "we could not
    /// tell" must not read as "safe to delete".
    public static func artifacts(inProjectsUntouchedFor days: Int,
                                 among projects: [DevProject],
                                 now: Date = Date()) -> Set<String> {
        var chosen: Set<String> = []
        for project in projects {
            guard let age = project.sourceAgeInDays(now: now), age >= days else { continue }
            for artifact in project.artifacts { chosen.insert(artifact.path) }
        }
        return chosen
    }
}

// No `import Foundation` here — see Fixtures.swift for why.
import Testing
@testable import OpenDiskLensCore

@Suite("Developer artifacts")
struct DevArtifactsTests {

    private func projects(_ f: Fixture) -> [DevProject] {
        DevArtifacts(ScanEngine().scan(rootPath: f.path)).projects()
    }

    private func artifactPaths(_ projects: [DevProject]) -> [String] {
        projects.flatMap { $0.artifacts.map(\.path) }
    }

    // MARK: - The manifest is the proof

    @Test("a build folder with nothing to prove it is never offered")
    func unprovenBuildIsNotOffered() throws {
        let f = try Fixture()
        defer { f.destroy() }
        // Modelled on a real directory on the author's machine: `public/build`
        // holding web assets, with no manifest anywhere near it. Matching on the
        // name alone would offer to delete it.
        try f.file("public/build/app.js", bytes: 40_000)
        try f.file("public/favicon.ico", bytes: 4_096)

        #expect(artifactPaths(projects(f)).isEmpty,
                "an unproven build/ was offered for removal")
    }

    @Test("package.json proves node_modules but never build")
    func packageJsonDoesNotProveBuild() throws {
        let f = try Fixture()
        defer { f.destroy() }
        // The costliest false positive found on this machine. In an
        // electron-builder project, `build/` is buildResources — hand-drawn app
        // icons that no build recreates. `lucida/build` really does hold
        // icon.ico, icon.png and icon.svg next to a package.json.
        try f.file("lucida/package.json", bytes: 2_048)
        try f.file("lucida/build/icon.svg", bytes: 20_000)
        try f.file("lucida/build/icon.png", bytes: 30_000)
        try f.file("lucida/node_modules/pkg/index.js", bytes: 90_000)

        let offered = artifactPaths(projects(f))
        #expect(offered.contains { $0.hasSuffix("/node_modules") })
        #expect(!offered.contains { $0.hasSuffix("/build") },
                "offered to delete hand-authored app icons")
    }

    @Test("artifacts belong to the outermost project, not to a nested module")
    func projectIsTheOutermostManifestInsideTheRepository() throws {
        let f = try Fixture()
        defer { f.destroy() }
        // A Flutter app with a Gradle sub-project, the shape of PortikaApp on this
        // machine: pubspec.yaml at the root, build.gradle.kts two levels down.
        // Both build folders are the app's output; a row called "app" would be
        // meaningless to whoever has to decide about it.
        try f.dir("PortikaApp/.git")
        try f.file("PortikaApp/pubspec.yaml", bytes: 1_024)
        try f.file("PortikaApp/build/flutter/out.dill", bytes: 50_000)
        try f.file("PortikaApp/android/app/build.gradle.kts", bytes: 2_048)
        try f.file("PortikaApp/android/app/build/outputs/app.apk", bytes: 70_000)

        let found = projects(f)
        #expect(found.count == 1, "the nested Gradle module became its own project")
        let project = try #require(found.first)
        #expect(project.name == "PortikaApp")
        #expect(project.artifacts.count == 2)
    }

    @Test("a repository boundary stops attribution escaping to a parent manifest")
    func repositoryBoundaryStopsTheWalk() throws {
        let f = try Fixture()
        defer { f.destroy() }
        // A stray package.json above a folder of checkouts must not fold every
        // repository below it into one row.
        try f.file("workspace/package.json", bytes: 512)
        try f.dir("workspace/inner/.git")
        try f.file("workspace/inner/package.json", bytes: 512)
        try f.file("workspace/inner/node_modules/pkg/index.js", bytes: 40_000)

        let project = try #require(projects(f).first)
        #expect(project.name == "inner", "attribution escaped the repository")
    }

    @Test("Package.swift proves .build but not build")
    func manifestProvesOneToolsConvention() throws {
        let f = try Fixture()
        defer { f.destroy() }
        // Also measured on a real project: SwiftPM writes `.build`, never `build`.
        // So a `build/` next to Package.swift is somebody's own output directory
        // and we know nothing about it. "This is a project" must not be mistaken
        // for "this tool generated that folder".
        try f.file("swiftproj/Package.swift", bytes: 2_048)
        try f.file("swiftproj/.build/debug/bin", bytes: 50_000)
        try f.file("swiftproj/build/dist/index.html", bytes: 30_000)

        let offered = artifactPaths(projects(f))
        #expect(offered.contains { $0.hasSuffix("/.build") })
        #expect(!offered.contains { $0.hasSuffix("/build") },
                "build/ was offered on the strength of a Package.swift")
    }

    @Test("a symlink wearing an artifact's name is not offered")
    func symlinkIsNotAnArtifact() throws {
        let f = try Fixture()
        defer { f.destroy() }
        let outside = try f.dir("outside")
        try f.file("outside/precious.txt", bytes: 10_000)
        try f.file("proj/package.json", bytes: 1_024)
        // Removing this would follow the link out of the project entirely.
        try f.symlink(at: "proj/node_modules", to: outside.path(percentEncoded: false))

        #expect(artifactPaths(projects(f)).isEmpty,
                "a symlink named node_modules was offered for removal")
    }

    // MARK: - Counting

    @Test("nested artifacts are counted once, outermost only")
    func nestedArtifactsCountedOnce() throws {
        let f = try Fixture()
        defer { f.destroy() }
        try f.file("proj/package.json", bytes: 1_024)
        try f.file("proj/node_modules/pkg/index.js", bytes: 40_000)
        try f.file("proj/node_modules/pkg/package.json", bytes: 512)
        // A nested node_modules is already inside the outer one's bytes.
        try f.file("proj/node_modules/pkg/node_modules/dep/index.js", bytes: 20_000)

        let found = projects(f)
        #expect(found.count == 1)
        let project = try #require(found.first)
        #expect(project.artifacts.count == 1, "the nested node_modules was offered too")
        #expect(project.bytes >= 60_000)
    }

    @Test("global caches exclude what projects() already reports per project")
    func globalCachesDoNotDoubleCountNodeModules() throws {
        let f = try Fixture()
        defer { f.destroy() }
        try f.file("proj/package.json", bytes: 1_024)
        try f.file("proj/node_modules/pkg/index.js", bytes: 40_000)

        let caches = DevArtifacts(ScanEngine().scan(rootPath: f.path)).globalCaches()
        // node_modules is a catalog entry as well; listing it in both places would
        // make the pane's total count the same bytes twice.
        #expect(!caches.contains { $0.category.title == "node_modules folders" })
        #expect(caches.allSatisfy { $0.category.audience == .developer })
    }

    // MARK: - Time

    @Test("an unreported timestamp is nil, never 1970")
    func zeroTimestampIsNotAnAncientDate() {
        #expect(DevArtifacts.date(0) == nil)
        #expect(DevArtifacts.date(1_700_000_000) != nil)
    }

    @Test("subtree mtime reports the newest file, not the directory's own")
    func subtreeModifiedFindsTheNewestDescendant() throws {
        let f = try Fixture()
        defer { f.destroy() }
        try f.file("proj/src/deep/today.txt", bytes: 1_024)
        // Backdate the directories only. Their own mtime now says "months ago"
        // while a file three levels down was written seconds ago — the exact case
        // that makes a raw directory mtime call a live project abandoned.
        try f.backdate("proj/src/deep", days: 200)
        try f.backdate("proj/src", days: 200)
        try f.backdate("proj", days: 200)

        let result = ScanEngine().scan(rootPath: f.path)
        let arena = result.arena
        let newest = DevArtifacts.subtreeModifiedTimes(arena)
        func node(named name: String) throws -> Int32 {
            try #require((1..<Int32(arena.count)).first { arena.name($0) == name })
        }
        let proj = try node(named: "proj")
        let today = try node(named: "today.txt")

        // The roll-up must equal the newest descendant exactly, not merely be
        // "recent" — a weaker check would pass on a directory mtime that happened
        // to be touched during the scan.
        #expect(newest[Int(proj)] == arena.modifiedTime(today),
                "the subtree roll-up missed a file modified today")
        #expect(arena.modifiedTime(proj) < newest[Int(proj)],
                "fixture did not actually backdate the directory")
    }

    @Test("source age ignores the artifacts, so a fresh install is not fresh work")
    func sourceAgeIgnoresArtifacts() throws {
        let f = try Fixture()
        defer { f.destroy() }
        try f.file("proj/package.json", bytes: 1_024)
        try f.file("proj/src/app.js", bytes: 8_192)
        // node_modules written just now — an `npm install` on an abandoned project.
        try f.file("proj/node_modules/pkg/index.js", bytes: 40_000)
        try f.backdate("proj/src/app.js", days: 120)
        try f.backdate("proj/src", days: 120)
        try f.backdate("proj/package.json", days: 120)
        try f.backdate("proj", days: 120)

        let project = try #require(projects(f).first)
        let age = try #require(project.sourceAgeInDays())
        #expect(age > 100, "a fresh npm install made an abandoned project look active")
        // The artifact itself is correctly recorded as new — the two clocks differ.
        let modules = try #require(project.artifacts.first)
        #expect(modules.lastBuilt != nil)
    }

    // MARK: - Selection

    @Test("an artifact with no project above it is not reported at all")
    func orphanArtifactInventsNoProject() throws {
        let f = try Fixture()
        defer { f.destroy() }
        // Measured on a home scan: `__pycache__` needs no manifest, so every
        // directory holding one became a "project" — including
        // `site-packages/numpy/distutils`. That is not a project, it is a folder
        // inside somebody else's package, and listing 273 of them at 12 KB each
        // buries the projects that actually matter.
        try f.file("site-packages/numpy/distutils/__pycache__/x.pyc", bytes: 12_000)
        // The same artifact inside a real project is still reported.
        try f.file("realproj/requirements.txt", bytes: 128)
        try f.file("realproj/app/__pycache__/y.pyc", bytes: 8_000)

        let found = projects(f)
        #expect(found.count == 1, "a folder with no manifest above it became a project")
        #expect(found.first?.name == "realproj")
        #expect(!artifactPaths(found).contains { $0.contains("distutils") })
    }

    @Test("an installed app's own bundled modules are never offered")
    func applicationStateIsNotAProject() throws {
        let f = try Fixture()
        defer { f.destroy() }
        // Measured on a home scan: Discord ships its modules with a package.json
        // each, under Application Support. They look exactly like projects. But no
        // `npm install` of the user's puts them back — removing them just breaks
        // the app, which makes this a correctness rule, not a tidiness one.
        try f.file("Library/Application Support/discord/modules/intents/package.json",
                   bytes: 512)
        try f.file("Library/Application Support/discord/modules/intents/node_modules/a/i.js",
                   bytes: 40_000)
        try f.file("code/mine/package.json", bytes: 512)
        try f.file("code/mine/node_modules/b/i.js", bytes: 40_000)

        let scan = ScanEngine().scan(rootPath: f.path)
        let found = DevArtifacts(scan, appStateRoot: f.path + "/Library").projects()
        #expect(found.count == 1, "an app's bundled modules were offered for removal")
        #expect(found.first?.name == "mine")
    }

    @Test("a git fetch is not editing")
    func gitMetadataDoesNotCountAsWork() throws {
        let f = try Fixture()
        defer { f.destroy() }
        // Measured on this machine: bidrush-mobile had no source file touched in a
        // month, but `.git/FETCH_HEAD` was two days old because an editor fetched
        // in the background. Counting it made five abandoned projects read as
        // active — the pane's whole judgement, inverted.
        try f.file("proj/package.json", bytes: 512)
        try f.file("proj/src/app.js", bytes: 8_192)
        try f.file("proj/node_modules/pkg/index.js", bytes: 40_000)
        try f.file("proj/.git/FETCH_HEAD", bytes: 256)   // written just now
        try f.backdate("proj/src/app.js", days: 130)
        try f.backdate("proj/src", days: 130)
        try f.backdate("proj/package.json", days: 130)
        try f.backdate("proj", days: 130)

        let project = try #require(projects(f).first)
        let age = try #require(project.sourceAgeInDays())
        #expect(age > 100, "a background git fetch made an abandoned project look active")
    }

    @Test("the threshold selection never reaches a project newer than the threshold")
    func thresholdSelectionSkipsActiveProjects() throws {
        // Dates are built through Core rather than named directly: a test file that
        // imports Testing must not import Foundation (see Fixtures.swift).
        let nowSeconds: Int32 = 1_800_000_000
        let now = try #require(DevArtifacts.date(nowSeconds))
        func project(_ name: String, ageInDays: Int32?) -> DevProject {
            let artifact = DevArtifact(
                kind: DevArtifacts.kinds[0], path: "/tmp/\(name)/node_modules",
                node: 1, bytes: 1_000, lastBuilt: nil)
            return DevProject(
                path: "/tmp/\(name)", name: name, artifacts: [artifact], bytes: 1_000,
                sourceLastTouched: ageInDays.flatMap {
                    DevArtifacts.date(nowSeconds - $0 * 86_400)
                })
        }
        let all = [project("dead", ageInDays: 145),
                   project("active", ageInDays: 3),
                   project("unknown", ageInDays: nil)]

        let chosen = DevSelection.artifacts(inProjectsUntouchedFor: 90, among: all, now: now)
        #expect(chosen == ["/tmp/dead/node_modules"])
        // "We could not tell how old this is" must not be spent as "safe to delete".
        #expect(!chosen.contains("/tmp/unknown/node_modules"))

        let selection = DevSelection(projects: all, chosen: chosen)
        let summary = selection.summary()
        #expect(summary.count == 1)
        #expect(summary.bytes == 1_000)
        // node_modules needs a network to come back, and the footer says so.
        #expect(summary.needingNetwork == 1)
        #expect(selection.removalItems.count == 1)
    }

    @Test("nothing is selected until the user selects it")
    func emptyByDefault() {
        let selection = DevSelection(projects: [], chosen: [])
        #expect(selection.summary() == DevSelection.Summary())
        #expect(selection.removalItems.isEmpty)
    }

    // MARK: - The catalog fix

    @Test("a category nested inside another is counted once")
    func nestedPathCategoriesCountedOnce() throws {
        let f = try Fixture()
        defer { f.destroy() }
        // The shape that made the real catalog over-report: Library/Caches holds
        // Library/Caches/Homebrew, and both are catalog entries, so the outer
        // total already contained the inner one.
        try f.file("Caches/Homebrew/bottle.tar", bytes: 60_000)
        try f.file("Caches/other/blob.bin", bytes: 20_000)

        func category(_ title: String, _ path: String) -> CleanCategory {
            CleanCategory(title: title, paths: [path], directoryNames: [],
                          fileKinds: [], withinPaths: [],
                          audience: .developer, risk: .safe,
                          consequence: "A fixture entry, long enough to satisfy the "
                              + "catalog honesty test.")
        }
        let result = ScanEngine().scan(rootPath: f.path)
        let findings = Categories(result, catalog: [
            category("Outer", f.path + "/Caches"),
            category("Inner", f.path + "/Caches/Homebrew"),
        ]).findings()

        #expect(findings.count == 1, "the nested category was counted a second time")
        #expect(findings.first?.category.title == "Outer")
        let total = findings.reduce(Int64(0)) { $0 + $1.bytes }
        #expect(total >= 80_000)
        // The bug: outer + inner summed to more bytes than the tree holds.
        #expect(total < 140_000, "nested categories double-counted their bytes")
    }
}

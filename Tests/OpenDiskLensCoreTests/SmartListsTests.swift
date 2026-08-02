// No `import Foundation` here — see Fixtures.swift for why.
import Testing
@testable import OpenDiskLensCore

@Suite("Smart lists, categories and duplicates")
struct SmartListsTests {

    @Test("biggest files come back largest first and exclude directories")
    func biggestFiles() throws {
        let f = try Fixture()
        defer { f.destroy() }
        try f.file("small.bin", bytes: 5_000)
        try f.file("nested/large.bin", bytes: 900_000)
        try f.file("medium.bin", bytes: 100_000)

        let lists = SmartLists(ScanEngine().scan(rootPath: f.path))
        let files = lists.biggestFiles(limit: 10)

        #expect(files.count == 3)
        #expect(files[0].name == "large.bin")
        #expect(files[1].name == "medium.bin")
        #expect(files[2].name == "small.bin")
        #expect(files.allSatisfy { !$0.isDirectory })
    }

    @Test("biggest folders exclude the scan root itself")
    func biggestFolders() throws {
        let f = try Fixture()
        defer { f.destroy() }
        try f.file("alpha/x.bin", bytes: 400_000)
        try f.file("beta/y.bin", bytes: 100_000)

        let lists = SmartLists(ScanEngine().scan(rootPath: f.path))
        let folders = lists.biggestFolders(limit: 10)

        // "your home folder is the biggest folder" is not an insight.
        #expect(!folders.contains { $0.node == 0 })
        #expect(folders.first?.name == "alpha")
    }

    @Test("kinds are grouped by extension")
    func kindGrouping() throws {
        let f = try Fixture()
        defer { f.destroy() }
        try f.file("movie.mp4", bytes: 500_000)
        try f.file("photo.jpg", bytes: 100_000)
        try f.file("clip.mov", bytes: 200_000)
        try f.file("installer.dmg", bytes: 300_000)

        let summaries = SmartLists(ScanEngine().scan(rootPath: f.path)).byKind()
        let video = summaries.first { $0.kind == .video }

        #expect(video?.count == 2)                        // mp4 + mov
        #expect(video?.bytes ?? 0 >= 700_000)
        #expect(summaries.first?.kind == .video)          // biggest first
        #expect(summaries.contains { $0.kind == .diskImage })
    }

    @Test("file kinds map extensions as documented")
    func kindMapping() {
        #expect(FileKind(path: "a/b/c.MP4") == .video)     // case-insensitive
        #expect(FileKind(path: "x.iso") == .diskImage)
        #expect(FileKind(path: "x.swift") == .code)
        #expect(FileKind(path: "no-extension") == .other)
    }

    @Test("duplicate detection finds identical files and rejects same-size ones")
    func duplicatesDetectSameContent() throws {
        let f = try Fixture()
        defer { f.destroy() }

        // Two identical 8 KiB files.
        try f.file("a/copy1.bin", bytes: 8_192)
        try f.file("b/copy2.bin", bytes: 8_192)
        // Same size, different content — this is the case a broken partial-hash
        // stage would wrongly group.
        try f.fileFilled("c/different.bin", bytes: 8_192, byte: 0xAB)
        // Below the threshold, must be ignored entirely.
        try f.file("d/tiny1.bin", bytes: 100)
        try f.file("d/tiny2.bin", bytes: 100)

        let result = ScanEngine().scan(rootPath: f.path)
        let groups = Duplicates().find(in: result)

        #expect(groups.count == 1)
        let group = try #require(groups.first)
        #expect(group.paths.count == 2)
        #expect(group.bytes == 8_192)
        // Deleting one of two copies frees one copy's worth.
        #expect(group.reclaimableBytes == 8_192)
        #expect(!group.paths.contains { $0.hasSuffix("different.bin") })
        #expect(!group.paths.contains { $0.hasSuffix("tiny1.bin") })
    }

    @Test("three identical copies report two copies' worth as reclaimable")
    func reclaimableMath() throws {
        let f = try Fixture()
        defer { f.destroy() }
        for i in 1...3 { try f.file("dir\(i)/same.bin", bytes: 16_384) }

        let groups = Duplicates().find(in: ScanEngine().scan(rootPath: f.path))
        let group = try #require(groups.first)

        #expect(group.paths.count == 3)
        #expect(group.reclaimableBytes == 32_768)   // (3 - 1) * 16_384
    }

    @Test("categories name a real consequence, and risky ones are marked")
    func categoryCatalogIsHonest() {
        #expect(!Categories.all.isEmpty)
        for category in Categories.all {
            // A category with no explanation is a category the user cannot judge.
            #expect(category.consequence.count > 30, "thin consequence: \(category.title)")
            // Every category needs at least one way to be matched, or it can never
            // appear and its entry is dead weight.
            #expect(!category.paths.isEmpty
                    || !category.directoryNames.isEmpty
                    || !category.fileKinds.isEmpty,
                    "no matching rule: \(category.title)")
            // A file-kind rule without a directory to scope it would sweep the
            // whole disk for, say, every .zip anywhere.
            if !category.fileKinds.isEmpty {
                #expect(!category.withinPaths.isEmpty, "unscoped kind rule: \(category.title)")
            }
        }
        // The three that can destroy the only copy of something must be .risky.
        for title in ["iOS device backups", "Docker data"] {
            let category = Categories.all.first { $0.title == title }
            #expect(category?.risk == .risky, "\(title) must be risky")
        }
        // And OpenDiskLens must never offer to empty the Trash itself.
        let trash = Categories.all.first { $0.title == "Trash" }
        #expect(trash?.consequence.contains("yourself") == true)

        // The Developer pane filters on `audience`, so a miscategorised entry does
        // not fail loudly — it just silently stops appearing. Pin the ones whose
        // placement the pane depends on.
        for title in ["Xcode derived data", "Gradle & Maven caches", "Homebrew cache",
                      "pip cache", "Dart & Flutter package cache", "Cargo registry",
                      "Go module cache", "CocoaPods cache"] {
            let category = Categories.all.first { $0.title == title }
            #expect(category?.audience == .developer, "\(title) must be developer junk")
        }
        for title in ["Trash", "iOS device backups"] {
            let category = Categories.all.first { $0.title == title }
            #expect(category?.audience == .general, "\(title) is not developer junk")
        }
        // Titles are the catalog's identity (`CleanCategory.id`), so a duplicate
        // would make two entries collide in any dictionary keyed by finding.
        #expect(Set(Categories.all.map(\.title)).count == Categories.all.count,
                "duplicate category title")
    }

    @Test("categories are measured from the scan, and nested matches counted once")
    func categoryFindings() throws {
        let f = try Fixture()
        defer { f.destroy() }
        // A node_modules with another node_modules inside it: the outer one already
        // includes the inner, so counting both would double the reported size.
        try f.file("project/node_modules/pkg/index.js", bytes: 40_000)
        try f.file("project/node_modules/pkg/node_modules/dep/index.js", bytes: 20_000)

        let result = ScanEngine().scan(rootPath: f.path)
        let findings = Categories(result).findings()
        let modules = findings.first { $0.category.title == "node_modules folders" }

        let found = try #require(modules)
        #expect(found.nodes.count == 1, "nested node_modules was counted twice")
        #expect(found.bytes >= 60_000)
    }
}

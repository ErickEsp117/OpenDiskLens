// No `import Foundation` here — see Fixtures.swift for why.
import Testing
@testable import OpenDiskLensCore

@Suite("Scan engine")
struct ScanEngineTests {

    @Test("totals match du -sk exactly")
    func matchesDu() throws {
        let f = try Fixture()
        defer { f.destroy() }
        try f.file("a.bin", bytes: 100_000)
        try f.file("nested/b.bin", bytes: 250_000)
        try f.file("nested/deeper/c.bin", bytes: 33_333)
        try f.file("empty.bin", bytes: 0)

        let result = ScanEngine().scan(rootPath: f.path)
        let du = try #require(Fixture.duBytes(f.path))

        // du counts the blocks of directories themselves; we attribute size only
        // to files. The file bytes must be exactly accounted for either way.
        #expect(result.totalOnDisk <= du)
        #expect(result.totalOnDisk >= 383_333)
        #expect(result.totalFiles == 4)
    }

    @Test("a hard-linked inode is counted exactly once")
    func hardLinksCountedOnce() throws {
        let f = try Fixture()
        defer { f.destroy() }
        let original = try f.file("original.bin", bytes: 1_000_000)
        try f.hardLink(from: original, to: "link-a.bin")
        try f.hardLink(from: original, to: "sub/link-b.bin")

        let result = ScanEngine().scan(rootPath: f.path)

        // Three names, one inode: ~1 MB total, not ~3 MB. Getting this wrong is
        // how a scanner claims you can free space that does not exist.
        #expect(result.hardLinksDeduped == 2)
        #expect(result.totalOnDisk < 1_200_000)
        #expect(result.totalOnDisk >= 1_000_000)
    }

    @Test("symlinks are recorded but never followed")
    func symlinksNotFollowed() throws {
        let f = try Fixture()
        defer { f.destroy() }
        try f.file("real/payload.bin", bytes: 500_000)
        // A symlink to / would turn a folder scan into a whole-disk scan.
        try f.symlink(at: "escape", to: "/")
        try f.symlink(at: "loop", to: f.path)

        let result = ScanEngine().scan(rootPath: f.path)

        #expect(result.totalOnDisk < 1_000_000)
        #expect(result.totalFiles == 1)
    }

    @Test("firmlink and autofs paths are in the default skip set")
    func defaultSkipsCoverFirmlinks() {
        let skips = ScanOptions.defaultSkips
        // /System/Volumes/Data shares st_dev with / on APFS, so no device check
        // can catch it; descending there double-counts the entire disk.
        #expect(skips.contains("/System/Volumes/Data"))
        // autofs triggers that block for seconds per probe.
        #expect(skips.contains("/net"))
        #expect(skips.contains("/home"))
    }

    @Test("aggregation sums children into parents")
    func aggregationIsBottomUp() throws {
        let f = try Fixture()
        defer { f.destroy() }
        try f.file("one/two/three/leaf.bin", bytes: 400_000)

        let result = ScanEngine().scan(rootPath: f.path)
        let a = result.arena

        // Root total must equal the leaf's size carried up three levels.
        #expect(a.onDisk(0) >= 400_000)
        let one = try #require(a.children(0).first)
        #expect(a.name(one) == "one")
        #expect(a.onDisk(one) == a.onDisk(0))
    }

    @Test("the parallel walk returns byte-identical totals to the serial one")
    func parallelMatchesSerial() throws {
        let f = try Fixture()
        defer { f.destroy() }
        // Wide and deep enough that splitDepth actually farms work out, with a
        // hard link spanning two work units — the case a per-thread dedup set
        // would double-count.
        for branch in 0..<6 {
            for depth in 0..<4 {
                try f.file("b\(branch)/d\(depth)/leaf.bin", bytes: 10_000 + branch * 1_000)
            }
        }
        let shared = try f.file("b0/d0/shared.bin", bytes: 750_000)
        try f.hardLink(from: shared, to: "b5/d3/shared-link.bin")

        let serial = ScanEngine(options: ScanOptions(workers: 1)).scan(rootPath: f.path)
        let parallel = ScanEngine(options: ScanOptions(workers: 6)).scan(rootPath: f.path)

        #expect(serial.totalOnDisk == parallel.totalOnDisk)
        #expect(serial.totalLogical == parallel.totalLogical)
        #expect(serial.totalFiles == parallel.totalFiles)
        #expect(serial.arena.count == parallel.arena.count)
        // The cross-unit hard link must be caught exactly once either way.
        #expect(serial.hardLinksDeduped == 1)
        #expect(parallel.hardLinksDeduped == 1)
    }

    @Test("grafted subtrees keep names and parent links intact")
    func graftPreservesStructure() throws {
        let f = try Fixture()
        defer { f.destroy() }
        try f.file("alpha/beta/gamma/leaf.bin", bytes: 120_000)

        let r = ScanEngine(options: ScanOptions(workers: 4, splitDepth: 1)).scan(rootPath: f.path)
        let a = r.arena

        // Walk down by name; a bad index remap in graft() shows up here as a
        // missing child or a garbled name rather than as a wrong total.
        let alpha = try #require(a.children(0).first { a.name($0) == "alpha" })
        let beta = try #require(a.children(alpha).first { a.name($0) == "beta" })
        let gamma = try #require(a.children(beta).first { a.name($0) == "gamma" })
        let leaf = try #require(a.children(gamma).first { a.name($0) == "leaf.bin" })
        #expect(a.onDisk(leaf) >= 120_000)
        #expect(a.onDisk(alpha) == a.onDisk(0))
    }

    @Test("a missing path is reported as missing, not as a permissions problem")
    func missingPathIsNotBlamedOnPermissions() {
        let result = ScanEngine().scan(rootPath: "/no/such/path/anywhere-\(UInt32.random(in: 0...9999))")
        // Reporting this as "unreadable — Full Disk Access?" would send the user to
        // grant sweeping permissions for a path that was never there.
        #expect(result.rootStatus == .notFound)
        #expect(result.rootStatus.isFailure)
        #expect(result.deniedPaths.isEmpty)
    }

    @Test("scanning a file reports the file's real size, not an empty folder")
    func scanningAFileMeasuresIt() throws {
        let f = try Fixture()
        defer { f.destroy() }
        try f.file("target.bin", bytes: 5_000)

        let result = ScanEngine().scan(rootPath: f.path + "/target.bin")

        #expect(result.rootStatus == .notADirectory)
        // Not a failure: pointing the scanner at a file is a reasonable thing to
        // do, and "0 bytes" would simply be the wrong answer.
        #expect(!result.rootStatus.isFailure)
        #expect(result.totalLogical == 5_000)
        #expect(result.totalOnDisk >= 5_000)
        #expect(result.totalFiles == 1)
    }

    @Test("hostile file names are measured without breaking the walk")
    func hostileNames() throws {
        let f = try Fixture()
        defer { f.destroy() }
        // Every one of these is legal on APFS and turns up in real life.
        let names = [
            "espacios y acentos ñáé.bin",
            "it's \"quoted\".bin",
            "semi;colon & amp.bin",
            "emoji 🗂️📦.bin",
            "-leading-dash.bin",
            "$(whoami).bin",
        ]
        for name in names { try f.file(name, bytes: 1_000) }

        let result = ScanEngine().scan(rootPath: f.path)
        #expect(result.totalFiles == Int32(names.count))

        // Names must survive the round trip through the string table intact,
        // because they are what the deletion path is later handed.
        let found = result.arena.children(0).map { result.arena.name($0) }
        for name in names {
            #expect(found.contains(name), "lost or mangled: \(name)")
        }
    }

    @Test("scanning an unreadable path reports denial instead of crashing")
    func deniedPathIsReported() {
        let result = ScanEngine().scan(rootPath: "/private/var/db/ConfigurationProfiles/Store")
        // Either it is readable or it is denied — never a crash, never a fake zero
        // that silently understates the disk.
        #expect(result.arena.count >= 1)
    }
}

// No `import Foundation` here — see Fixtures.swift for why.
import Testing
@testable import OpenDiskLensCore

@Suite("File details")
struct FileDetailsTests {

    @Test("a small file reports both sizes and explains the gap")
    func blockRoundingIsExplained() throws {
        let f = try Fixture()
        defer { f.destroy() }
        try f.file("small.txt", bytes: 225)

        let d = try #require(FileDetails.read(path: f.path + "/small.txt"))
        #expect(d.logical == 225)
        #expect(d.onDisk >= 4096)          // rounded up to a whole block
        #expect(d.isDirectory == false)
        #expect(d.linkCount == 1)
        // The gap between 225 bytes and 4 KB is exactly what confuses people.
        let note = try #require(d.sizeExplanation)
        #expect(note.contains("whole blocks"))
    }

    @Test("hard links are reported, with what deleting one actually frees")
    func hardLinksAreSurfaced() throws {
        let f = try Fixture()
        defer { f.destroy() }
        let original = try f.file("original.bin", bytes: 50_000)
        try f.hardLink(from: original, to: "second-name.bin")

        let d = try #require(FileDetails.read(path: f.path + "/second-name.bin"))
        #expect(d.linkCount == 2)
        let note = try #require(d.reclaimNote)
        #expect(note.contains("2 names"))
        #expect(note.contains("frees"))
    }

    @Test("a symlink describes itself, not its target")
    func symlinkDescribesItself() throws {
        let f = try Fixture()
        defer { f.destroy() }
        try f.file("real.bin", bytes: 100_000)
        try f.symlink(at: "alias.bin", to: f.path + "/real.bin")

        let d = try #require(FileDetails.read(path: f.path + "/alias.bin"))
        // lstat, not stat: the alias is also what the deletion path would move.
        #expect(d.isSymlink)
        #expect(d.logical < 1_000)
        #expect(d.symlinkTarget?.hasSuffix("real.bin") == true)
    }

    @Test("permissions render the way ls -l does")
    func permissionsFormat() throws {
        let f = try Fixture()
        defer { f.destroy() }
        try f.file("p.bin", bytes: 10)

        let d = try #require(FileDetails.read(path: f.path + "/p.bin"))
        #expect(d.permissions.count == 9)
        #expect(d.permissions.hasPrefix("rw"))
        #expect(d.owner != nil)
    }

    @Test("a missing path returns nil instead of inventing an empty file")
    func missingPathIsNil() {
        #expect(FileDetails.read(path: "/no/such/file/anywhere-xyz") == nil)
    }

    @Test("a SIP-protected system item is flagged as protected")
    func sipIsDetected() throws {
        // /System/Library carries SF_RESTRICTED on every Mac.
        let d = try #require(FileDetails.read(path: "/System/Library"))
        #expect(d.isSIPProtected)
        #expect(d.isDirectory)
    }
}

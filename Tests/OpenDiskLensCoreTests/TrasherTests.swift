// No `import Foundation` here — see Fixtures.swift for why. Foundation's type
// names are not even reachable transitively, so these tests talk to the
// filesystem through POSIX; `Darwin` has no cross-import overlay to break.
import Darwin
import Testing
@testable import OpenDiskLensCore

@Suite("Reversible deletion")
struct TrasherTests {

    // `.fileManagerOnly` everywhere below: the test process runs no main run loop,
    // and `NSWorkspace.recycle`'s completion handler would therefore never fire.
    private let trasher = Trasher(strategy: .fileManagerOnly)

    @Test("a trashed file leaves its path, and undo restores it byte-identically")
    func trashThenUndoRestoresBytes() async throws {
        let f = try Fixture()
        defer { f.destroy() }
        let victim = f.path + "/opendisklens-test-victim.bin"
        // A recognizable pattern rather than zeros: a truncated or re-created file
        // would still compare equal if every byte were the same.
        let payload: [UInt8] = (0..<4096).map { UInt8($0 % 251) }
        try #require(writeFile(victim, payload))

        let transaction = await trasher.trash([victim])

        #expect(transaction.failed.isEmpty)
        #expect(transaction.moved.count == 1)
        let moved = try #require(transaction.moved.first)
        // The record must hold the canonical original path, or undo puts the file
        // back somewhere that only looks like where it came from.
        #expect(moved.originalPath == Trasher.canonicalPath(victim))
        #expect(!exists(victim))
        #expect(exists(moved.trashedPath))

        let failures = await trasher.undo(transaction)

        #expect(failures.isEmpty)
        #expect(exists(victim))
        #expect(readFile(victim) == payload)
        #expect(!exists(moved.trashedPath))
    }

    @Test("undo restores what it can and reports what it cannot")
    func undoReportsPerItemFailures() async throws {
        let f = try Fixture()
        defer { f.destroy() }
        let kept = f.path + "/keep/opendisklens-test-a.bin"
        let orphan = f.path + "/gone/opendisklens-test-b.bin"
        try #require(writeFile(kept, [1, 2, 3]))
        try #require(writeFile(orphan, [4, 5, 6]))

        let transaction = await trasher.trash([kept, orphan])
        #expect(transaction.moved.count == 2)

        // The directory the second item came from is gone by the time undo runs —
        // the everyday case of "I deleted the folder afterwards".
        try #require(rmdir(f.path + "/gone") == 0)

        let failures = await trasher.undo(transaction)

        // One failure, and the other item still went home. A batch that threw
        // would have abandoned both in the Trash.
        #expect(failures.count == 1)
        #expect(exists(kept))
        let orphanRecord = try #require(
            transaction.moved.first { $0.originalPath == Trasher.canonicalPath(orphan) })
        #expect(failures.first?.path == orphanRecord.trashedPath)

        // Leave the real Trash as we found it: recreate the parent and retry just
        // that one item, which is also the fix a UI would offer.
        try #require(mkdir(f.path + "/gone", 0o755) == 0)
        let retry = await trasher.undo(
            TrashTransaction(moved: [orphanRecord], failed: []))
        #expect(retry.isEmpty)
        #expect(exists(orphan))
    }

    @Test("canonicalPath resolves the parent chain but never the leaf")
    func canonicalResolvesParentsOnly() throws {
        let f = try Fixture()
        defer { f.destroy() }
        try f.file("real/payload.bin", bytes: 64)
        _ = try f.symlink(at: "alias.bin", to: f.path + "/real/payload.bin")
        _ = try f.symlink(at: "link-to-real", to: f.path + "/real")

        // Resolving the leaf would return .../real/payload.bin, i.e. trash the
        // target instead of the alias the user actually picked.
        let alias = Trasher.canonicalPath(f.path + "/alias.bin")
        #expect(alias.hasSuffix("/alias.bin"))

        // Parents, on the other hand, must resolve: two names for one directory
        // are one item, not two.
        #expect(Trasher.canonicalPath(f.path + "/link-to-real/payload.bin")
                == Trasher.canonicalPath(f.path + "/real/payload.bin"))
        #expect(Trasher.canonicalPath(f.path + "/real/../real/payload.bin")
                == Trasher.canonicalPath(f.path + "/real/payload.bin"))
        // `/tmp` is a symlink to `/private/tmp`: the parent chain resolves even
        // when the leaf does not exist, which is what keeps an item's identity
        // stable across the move that removes it.
        #expect(Trasher.canonicalPath("/tmp/opendisklens-does-not-exist.bin")
                == "/private/tmp/opendisklens-does-not-exist.bin")
        // The same symlink *as the leaf* stays itself — trashing "/tmp" means the
        // link, never the directory behind it.
        #expect(Trasher.canonicalPath("/tmp") == "/tmp")
        // A parent that no longer exists must not mint a second identity.
        #expect(Trasher.canonicalPath(f.path + "/vanished/child.bin")
                == Trasher.canonicalPath(f.path) + "/vanished/child.bin")
    }

    @Test("a writable volume reports Trash support, a system volume does not")
    func capabilityProbe() throws {
        let f = try Fixture()
        defer { f.destroy() }
        try f.file("probe.bin", bytes: 1)

        #expect(Trasher.trashCapability(forItemAt: f.path + "/probe.bin") == .available)
        // Deletion must never be offered on a volume with no Trash. Preboot has
        // none, which is the closest stand-in for a FAT stick or an SMB share
        // that a test can rely on being mounted.
        #expect(Trasher.trashCapability(forItemAt: "/System/Volumes/Preboot") != .available)
    }

    @Test("the queue rejects a child of a queued folder, and a parent of a queued file")
    func queueRejectsOverlap() throws {
        let f = try Fixture()
        defer { f.destroy() }
        try f.file("Caches/one.bin", bytes: 1_000)
        let folder = Trasher.canonicalPath(f.path + "/Caches")
        let file = Trasher.canonicalPath(f.path + "/Caches/one.bin")

        var parentFirst = RemovalQueue()
        #expect(parentFirst.add(RemovalItem(path: folder, onDisk: 4_000)) == .added)
        // Queueing the file too would count its bytes a second time.
        #expect(parentFirst.add(RemovalItem(path: file, onDisk: 1_000)) == .coveredBy(folder))
        #expect(parentFirst.count == 1)
        #expect(parentFirst.reclaimableBytes == 4_000)

        var childFirst = RemovalQueue()
        #expect(childFirst.add(RemovalItem(path: file, onDisk: 1_000)) == .added)
        #expect(childFirst.add(RemovalItem(path: folder, onDisk: 4_000)) == .contains([file]))
        #expect(childFirst.count == 1)
        #expect(childFirst.reclaimableBytes == 1_000)
    }

    @Test("a sibling that merely shares a name prefix is not treated as a child")
    func siblingPrefixIsNotAChild() throws {
        let f = try Fixture()
        defer { f.destroy() }
        _ = try f.dir("Downloads")
        _ = try f.dir("Downloads2")

        var queue = RemovalQueue()
        #expect(queue.add(RemovalItem(path: f.path + "/Downloads", onDisk: 10)) == .added)
        #expect(queue.add(RemovalItem(path: f.path + "/Downloads2", onDisk: 20)) == .added)
        #expect(queue.count == 2)
        #expect(queue.reclaimableBytes == 30)
    }

    @Test("two spellings of one path are a single entry")
    func dedupesSpellings() throws {
        let f = try Fixture()
        defer { f.destroy() }
        try f.file("a/f.bin", bytes: 2_048)

        var queue = RemovalQueue()
        #expect(queue.add(RemovalItem(path: f.path + "/a/f.bin", onDisk: 2_048)) == .added)
        #expect(queue.add(RemovalItem(path: f.path + "/a/../a/f.bin", onDisk: 2_048)) == .duplicate)
        #expect(queue.count == 1)
        #expect(queue.reclaimableBytes == 2_048)
    }

    @Test("totals and flags follow add and remove")
    func totalsFollowMutations() throws {
        let f = try Fixture()
        defer { f.destroy() }
        try f.file("one.bin", bytes: 1)
        try f.file("two.bin", bytes: 1)
        try f.file("three.bin", bytes: 1)

        var queue = RemovalQueue()
        #expect(queue.count == 0)
        #expect(queue.reclaimableBytes == 0)
        #expect(!queue.requiresAdmin)
        #expect(!queue.hasTrashlessVolume)

        queue.add(RemovalItem(path: f.path + "/one.bin", onDisk: 1_000))
        queue.add(RemovalItem(path: f.path + "/two.bin", onDisk: 2_500, requiresAdmin: true))
        queue.add(RemovalItem(path: f.path + "/three.bin", onDisk: 500, trashUnsupported: true))
        #expect(queue.count == 3)
        #expect(queue.reclaimableBytes == 4_000)
        #expect(queue.requiresAdmin)
        #expect(queue.hasTrashlessVolume)
        #expect(queue.paths.count == 3)

        // Removal takes an unresolved spelling, as the UI will.
        let removedTwo = queue.remove(path: f.path + "/./two.bin")
        #expect(removedTwo)
        #expect(queue.count == 2)
        #expect(queue.reclaimableBytes == 1_500)
        #expect(!queue.requiresAdmin)
        #expect(queue.hasTrashlessVolume)

        let removedMissing = queue.remove(path: f.path + "/never-queued.bin")
        #expect(!removedMissing)
        #expect(queue.contains(path: f.path + "/one.bin"))

        queue.removeAll()
        #expect(queue.count == 0)
        #expect(queue.reclaimableBytes == 0)
        #expect(!queue.hasTrashlessVolume)
    }

    // MARK: - POSIX helpers

    private func exists(_ path: String) -> Bool { access(path, F_OK) == 0 }

    /// Creates intermediate directories the way the fixtures do, then writes.
    private func writeFile(_ path: String, _ bytes: [UInt8]) -> Bool {
        if let slash = path.lastIndex(of: "/") {
            mkdir(String(path[path.startIndex..<slash]), 0o755)
        }
        let fd = open(path, O_CREAT | O_WRONLY | O_TRUNC, 0o644)
        guard fd >= 0 else { return false }
        defer { close(fd) }
        return write(fd, bytes, bytes.count) == bytes.count
    }

    private func readFile(_ path: String) -> [UInt8]? {
        let fd = open(path, O_RDONLY)
        guard fd >= 0 else { return nil }
        defer { close(fd) }
        var buffer = [UInt8](repeating: 0, count: 1 << 16)
        let read = Darwin.read(fd, &buffer, buffer.count)
        guard read >= 0 else { return nil }
        return Array(buffer[0..<read])
    }
}

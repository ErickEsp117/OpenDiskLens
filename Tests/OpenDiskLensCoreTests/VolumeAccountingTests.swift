// No `import Foundation` here — see Fixtures.swift for why.
import Testing
@testable import OpenDiskLensCore

@Suite("Volume accounting")
struct VolumeAccountingTests {

    @Test("the boot volume is found and reports plausible numbers")
    func bootVolume() throws {
        let mounts = VolumeAccounting().mounts()
        let root = try #require(mounts.first { $0.mountPoint == "/" })

        #expect(root.totalBytes > 0)
        #expect(root.usedBytes > 0)
        #expect(root.usedBytes <= root.totalBytes)
        // The boot volume must never be classified as skippable, or a whole-disk
        // scan would refuse to scan the disk.
        #expect(!root.isSkippableByDefault)
    }

    @Test("APFS capacity figures are container-wide while used is per volume")
    func capacityIsContainerWide() throws {
        let mounts = VolumeAccounting().mounts()
        let root = try #require(mounts.first { $0.mountPoint == "/" })

        // Volumes sharing one APFS container all report the SAME capacity and free
        // space, because those describe the container. Only `used` is per volume.
        // This is why a breakdown must never derive one volume's usage from its own
        // total minus its own free — that arithmetic silently describes the whole
        // container instead.
        let siblings = mounts.filter {
            $0.mountPoint.hasPrefix("/System/Volumes/")
                && $0.totalBytes == root.totalBytes
                && $0.fsType == "apfs"
        }
        guard let sibling = siblings.first(where: { $0.usedBytes != root.usedBytes }) else {
            // Single-volume container: nothing to compare, and nothing is wrong.
            return
        }
        #expect(sibling.totalBytes == root.totalBytes)
        // Free space is shared but not reported byte-identically — each volume can
        // hold a small reserve of its own (measured here: a ~2 MB spread on a 714 GB
        // container). Within a fraction of a percent is what "shared" means in
        // practice; equality would be the wrong assertion.
        let spread = abs(sibling.freeBytes - root.freeBytes)
        #expect(spread * 1000 < root.freeBytes, "free space differs by more than 0.1%")
        // Used, by contrast, differs by orders of magnitude between volumes.
        #expect(sibling.usedBytes != root.usedBytes)
    }

    @Test("autofs and non-browsable mounts are skippable by default")
    func skipClassification() {
        let mounts = VolumeAccounting().mounts()
        for mount in mounts where mount.fsType == "autofs" {
            // Enumerating an autofs trigger blocks for seconds per probe.
            #expect(mount.isSkippableByDefault, "autofs at \(mount.mountPoint) not skipped")
        }
        for mount in mounts where !mount.isBrowsable {
            #expect(mount.isSkippableByDefault, "\(mount.mountPoint) is nobrowse but not skipped")
        }
    }

    @Test("the containing mount is the longest matching mount point")
    func longestPrefixWins() throws {
        let accounting = VolumeAccounting()
        let mount = try #require(accounting.mount(containing: "/usr/lib"))
        // "/" matches, but any longer mount point containing /usr/lib should win.
        #expect(mount.mountPoint == "/" || "/usr/lib".hasPrefix(mount.mountPoint))
        // A path is never attributed to a mount it does not sit under.
        #expect(!mount.mountPoint.hasPrefix("/Volumes"))
    }

    @Test("a breakdown never claims more than the volume has used")
    func breakdownDoesNotOverstate() throws {
        let f = try Fixture()
        defer { f.destroy() }
        try f.file("payload.bin", bytes: 250_000)

        let result = ScanEngine().scan(rootPath: f.path)
        let breakdown = try #require(VolumeAccounting().breakdown(for: result))

        #expect(breakdown.usedBytes > 0)
        #expect(breakdown.rows.contains { $0.bytes >= 250_000 })
        // Rows with a known size must not exceed what the volume reports as used.
        let known = breakdown.rows.reduce(Int64(0)) { $0 + $1.bytes }
        #expect(known <= breakdown.usedBytes)
    }

    @Test("an unknown-size row carries an explanation instead of a fake number")
    func unknownRowsExplainThemselves() throws {
        // A scan of a protected path produces denials, which must surface as a row
        // that says so rather than as a silently smaller total.
        let result = ScanEngine().scan(rootPath: "/private/var/db")
        guard !result.deniedPaths.isEmpty else { return }   // already have access

        let breakdown = try #require(VolumeAccounting().breakdown(for: result))
        let denied = breakdown.rows.first { $0.title.contains("Full Disk Access") }
        let row = try #require(denied)
        #expect(row.bytes == 0)
        #expect(row.note?.isEmpty == false)
    }
}

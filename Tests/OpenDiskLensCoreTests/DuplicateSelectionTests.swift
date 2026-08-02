// No `import Foundation` here — see Fixtures.swift for why.
import Testing
@testable import OpenDiskLensCore

@Suite("Duplicate selection")
struct DuplicateSelectionTests {

    /// Three copies of a 1 MB file, one group.
    private func group(_ paths: [String], bytes: Int64 = 1_000_000) -> DuplicateGroup {
        DuplicateGroup(paths: paths, bytes: bytes, bytesOnDisk: bytes)
    }

    @Test("the quoted total counts every ticked copy, not the keep-one figure")
    func totalCountsTickedCopies() {
        let g = group(["/a", "/b", "/c"])

        // Keeping one copy: two copies' worth.
        #expect(g.reclaimableBytes == 2_000_000)

        // Ticking one copy must quote one copy's worth, not the group's.
        let one = DuplicateSelection(groups: [g], chosen: ["/b"])
        #expect(one.reclaimableBytes == 1_000_000)
        #expect(one.count == 1)

        // Ticking ALL of them must quote three copies' worth. Quoting
        // `reclaimableBytes` here would understate the removal by the copy the
        // user is also deleting — the whole reason this type exists.
        let all = DuplicateSelection(groups: [g], chosen: ["/a", "/b", "/c"])
        #expect(all.reclaimableBytes == 3_000_000)
        #expect(all.count == 3)
    }

    @Test("a selection that takes the last copy is reported as such")
    func lastCopyIsFlagged() {
        let full = group(["/a", "/b"])
        let partial = group(["/x", "/y", "/z"])
        let groups = [full, partial]

        // Every copy of `full` ticked, only some of `partial`.
        let selection = DuplicateSelection(groups: groups, chosen: ["/a", "/b", "/x"])
        let losing = selection.groupsLosingEveryCopy
        #expect(losing.count == 1)
        #expect(losing.first?.paths == ["/a", "/b"])

        // Leaving one copy anywhere means nothing is being lost outright.
        let safe = DuplicateSelection(groups: groups, chosen: ["/a", "/x", "/y"])
        #expect(safe.groupsLosingEveryCopy.isEmpty)
    }

    @Test("the convenience selection never takes every copy of a group")
    func allButFirstAlwaysKeepsOne() {
        let groups = [group(["/a", "/b", "/c"]), group(["/p", "/q"]), group(["/solo1", "/solo2"])]
        let chosen = DuplicateSelection.allButFirstCopy(in: groups)
        let selection = DuplicateSelection(groups: groups, chosen: chosen)

        // The point of the button: one copy of each group survives. If this ever
        // regresses, one press silently deletes originals.
        #expect(selection.groupsLosingEveryCopy.isEmpty)
        for g in groups {
            #expect(g.paths.contains { !chosen.contains($0) }, "no survivor in \(g.paths)")
        }
        // And it does select everything else: 2 + 1 + 1.
        #expect(selection.count == 4)
    }

    @Test("the one-pass summary agrees with the properties it replaces")
    func summaryMatchesProperties() {
        // The UI reads `summary()` and the tests above read the properties. If the
        // two ever disagree, the figure a user confirms a deletion against is not
        // the figure anything here checks.
        let groups = [group(["/a", "/b", "/c"]), group(["/p", "/q"], bytes: 8_000)]
        for chosen in [Set<String>(), ["/a"], ["/p", "/q"], ["/a", "/b", "/c", "/p"]] {
            let selection = DuplicateSelection(groups: groups, chosen: Set(chosen))
            let summary = selection.summary()
            #expect(summary.bytes == selection.reclaimableBytes)
            #expect(summary.count == selection.count)
            #expect(summary.groupsLosingEveryCopy == selection.groupsLosingEveryCopy.count)
        }
    }

    @Test("nothing is ticked until the user ticks it")
    func emptyByDefault() {
        // Safety invariant 4 applied to duplicates: which copy is "the original"
        // is a guess, and a guess is displayed, never pre-selected.
        let selection = DuplicateSelection(groups: [group(["/a", "/b"])], chosen: [])
        #expect(selection.count == 0)
        #expect(selection.reclaimableBytes == 0)
        #expect(selection.removalItems.isEmpty)
        #expect(selection.groupsLosingEveryCopy.isEmpty)
    }

    @Test("removal items carry only the ticked copies, at one copy's size each")
    func removalItemsMatchSelection() throws {
        let f = try Fixture()
        defer { f.destroy() }
        // Real files, because RemovalItem canonicalizes the path it is handed.
        let a = try f.file("dupes/one.bin", bytes: 40_000)
        let b = try f.file("dupes/two.bin", bytes: 40_000)
        try f.file("dupes/three.bin", bytes: 40_000)

        let paths = [a, b].map { $0.path(percentEncoded: false) }
            + [f.path + "/dupes/three.bin"]
        let g = group(paths.sorted(), bytes: 40_000)

        let selection = DuplicateSelection(groups: [g], chosen: Set(paths.prefix(2)))
        let items = selection.removalItems
        #expect(items.count == 2)
        #expect(items.allSatisfy { $0.onDisk == 40_000 })
        // Every staged path must be one the user actually ticked.
        for item in items {
            #expect(paths.prefix(2).contains { Trasher.canonicalPath($0) == item.path })
        }
    }
}

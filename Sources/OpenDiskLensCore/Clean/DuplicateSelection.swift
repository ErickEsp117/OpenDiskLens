import Foundation

/// What the user has ticked in the duplicates pane, and what removing it costs.
///
/// The arithmetic lives here rather than in the view because a confirmation sheet
/// quoting a number the tests never see is how a tool ends up lying about a
/// deletion. `DuplicateGroup.reclaimableBytes` deliberately answers a different
/// question — "what if I keep one copy" — and is the wrong figure to quote once
/// the user is choosing copies individually.
public struct DuplicateSelection: Sendable {
    public let groups: [DuplicateGroup]
    /// Ticked paths, as spelled in `DuplicateGroup.paths`.
    public let chosen: Set<String>

    public init(groups: [DuplicateGroup], chosen: Set<String>) {
        self.groups = groups
        self.chosen = chosen
    }

    /// Bytes freed by removing exactly what is ticked.
    ///
    /// Counted per ticked copy, never from `DuplicateGroup.reclaimableBytes`: that
    /// figure assumes one copy survives, and when the user has ticked every copy
    /// in a group the assumption is false — it would understate what is being
    /// removed by exactly the copy they are also deleting.
    public var reclaimableBytes: Int64 {
        groups.reduce(Int64(0)) { total, group in
            total + Int64(group.paths.count { chosen.contains($0) }) * group.bytesOnDisk
        }
    }

    public var count: Int {
        groups.reduce(0) { $0 + $1.paths.count { chosen.contains($0) } }
    }

    /// Groups whose every copy is ticked — the content would be gone, not
    /// deduplicated.
    ///
    /// This pane's promise is that it removes redundancy, so a selection that
    /// takes the last copy has to be said out loud before it is staged. The move
    /// is still reversible through the Trash; what would not be recoverable is the
    /// user's belief that a copy survived.
    public var groupsLosingEveryCopy: [DuplicateGroup] {
        groups.filter { !$0.paths.isEmpty && $0.paths.allSatisfy { chosen.contains($0) } }
    }

    public var removalItems: [RemovalItem] {
        groups.flatMap { group in
            group.paths.filter { chosen.contains($0) }
                .map { RemovalItem(path: $0, onDisk: group.bytesOnDisk) }
        }
    }

    /// The three figures above, in one pass instead of three.
    ///
    /// Measured on a real 48 908-group home-folder scan with 154 327 copies
    /// ticked: each property walks every path in every group, so a UI that shows
    /// all three pays for ~600 000 set lookups every time it renders. This exists
    /// so it pays for ~200 000 once per change instead.
    public struct Summary: Sendable, Equatable {
        public var bytes: Int64 = 0
        public var count: Int = 0
        public var groupsLosingEveryCopy: Int = 0

        public init() {}
    }

    public func summary() -> Summary {
        var result = Summary()
        for group in groups {
            var ticked = 0
            for path in group.paths where chosen.contains(path) { ticked += 1 }
            guard ticked > 0 else { continue }
            result.bytes += Int64(ticked) * group.bytesOnDisk
            result.count += ticked
            if ticked == group.paths.count { result.groupsLosingEveryCopy += 1 }
        }
        return result
    }

    /// Ticks every copy but the first in each group.
    ///
    /// Offered as an explicit button, never as a default: safety invariant 4 is
    /// that the app does not pre-tick a file it merely guessed at, and which copy
    /// of an identical set is "the original" is exactly such a guess. The retained
    /// copy is the alphabetically first path — arbitrary, and the UI says so.
    public static func allButFirstCopy(in groups: [DuplicateGroup]) -> Set<String> {
        Set(groups.flatMap { $0.paths.sorted().dropFirst() })
    }
}

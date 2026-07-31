import Foundation
import OpenDiskLensCore

/// One drawn arc.
struct SunburstArc: Identifiable, Equatable {
    /// Node index, or nil for a synthetic "Other" aggregate.
    let node: Int32?
    let ring: Int
    /// Radians, clockwise from straight up.
    let start: Double
    let end: Double
    let bytes: Int64
    let name: String
    let isDirectory: Bool

    var id: String { "\(ring)-\(start)-\(node ?? -1)" }
    var sweep: Double { end - start }
}

/// Turns a subtree into a bounded set of arcs.
///
/// The hard constraint is that a directory can hold half a million entries, and
/// no amount of GPU will make half a million sub-degree arcs useful or fast. Two
/// rules keep it bounded and honest:
///
/// - children below a minimum sweep are folded into one "Other" arc rather than
///   dropped, so the ring still sums to its parent;
/// - only `maxRings` levels are laid out, because deeper rings are thinner than
///   a pixel anyway.
struct SunburstLayout {
    var maxRings = 4
    /// Anything thinner than this is invisible and unclickable, so it gets folded.
    var minSweepRadians = 0.012   // ~0.7°
    var maxArcs = 2000

    /// Lays out `root`'s subtree. Ring 0 is `root`'s children.
    func arcs(arena: NodeArena, root: Int32) -> [SunburstArc] {
        var out: [SunburstArc] = []
        out.reserveCapacity(256)
        let total = arena.onDisk(root)
        guard total > 0 else { return [] }

        layout(arena: arena, node: root, ring: 0,
               start: 0, end: 2 * .pi, into: &out)
        return out
    }

    private func layout(
        arena: NodeArena, node: Int32, ring: Int,
        start: Double, end: Double, into out: inout [SunburstArc]
    ) {
        guard ring < maxRings, out.count < maxArcs else { return }
        let span = end - start
        guard span > minSweepRadians else { return }

        let parentBytes = arena.onDisk(node)
        guard parentBytes > 0 else { return }

        // Largest first, so the folded remainder is always the small tail.
        let children = arena.children(node)
            .filter { arena.onDisk($0) > 0 }
            .sorted { arena.onDisk($0) > arena.onDisk($1) }

        var cursor = start
        var foldedBytes: Int64 = 0
        var foldedCount = 0

        for child in children {
            let bytes = arena.onDisk(child)
            let sweep = span * Double(bytes) / Double(parentBytes)

            if sweep < minSweepRadians {
                // Fold rather than drop: the ring must still add up to its parent,
                // otherwise the picture quietly lies about where space went.
                foldedBytes += bytes
                foldedCount += 1
                continue
            }

            let arc = SunburstArc(
                node: child, ring: ring, start: cursor, end: cursor + sweep,
                bytes: bytes, name: arena.name(child),
                isDirectory: arena.isDirectory(child))
            out.append(arc)

            if arena.isDirectory(child) {
                layout(arena: arena, node: child, ring: ring + 1,
                       start: cursor, end: cursor + sweep, into: &out)
            }
            cursor += sweep
            if out.count >= maxArcs { break }
        }

        if foldedBytes > 0 {
            let sweep = span * Double(foldedBytes) / Double(parentBytes)
            out.append(SunburstArc(
                node: nil, ring: ring, start: cursor, end: cursor + sweep,
                bytes: foldedBytes,
                name: foldedCount == 1 ? "1 smaller item" : "\(foldedCount) smaller items",
                isDirectory: false))
        }
    }

    /// Finds the arc under a point, analytically.
    ///
    /// Converting the point to (angle, radius) and comparing is O(arcs) with no
    /// per-shape hit region — asking SwiftUI to hit-test thousands of `Path`s
    /// would be both slower and less precise near arc seams.
    static func hitTest(
        arcs: [SunburstArc], point: CGPoint, center: CGPoint,
        innerRadius: Double, ringWidth: Double
    ) -> SunburstArc? {
        let dx = point.x - center.x
        let dy = point.y - center.y
        let radius = (dx * dx + dy * dy).squareRoot()
        guard radius >= innerRadius else { return nil }

        let ring = Int((radius - innerRadius) / ringWidth)
        guard ring >= 0 else { return nil }

        // atan2 gives -π…π measured from +x counter-clockwise; arcs are measured
        // clockwise from straight up, so rotate and normalize into 0…2π.
        var angle = atan2(dy, dx) + .pi / 2
        if angle < 0 { angle += 2 * .pi }
        if angle >= 2 * .pi { angle -= 2 * .pi }

        return arcs.first { $0.ring == ring && angle >= $0.start && angle < $0.end }
    }
}

import SwiftUI
import OpenDiskLensCore

/// The sunburst: concentric rings where a folder's slice is proportional to its
/// size, drawn with `Canvas` in one pass.
///
/// One `Canvas` rather than a `Path` view per arc: at a few hundred arcs the view
/// tree alone would cost more than the drawing does.
struct SunburstView: View {
    let arena: NodeArena
    let root: Int32
    var onDrill: (Int32) -> Void
    var onHover: (SunburstArc?) -> Void

    @State private var arcs: [SunburstArc] = []
    @State private var hovered: SunburstArc?

    private let layout = SunburstLayout()

    var body: some View {
        GeometryReader { geo in
            // Draw into the geometry we are given and centre a circle inside it.
            //
            // An earlier version pinned the canvas to an explicit square with
            // `.frame(width: side, height: side)`. That made the view demand as
            // much height as it had width, so the window grew taller, which made
            // the pane wider, which demanded more height — a feedback loop that
            // drove the window to 2 636 pt on a 985 pt screen. A chart must take
            // the space it is offered and never ask for more.
            let side = min(geo.size.width, geo.size.height)
            let center = CGPoint(x: geo.size.width / 2, y: geo.size.height / 2)
            let outer = side / 2 - 8
            let inner = outer * 0.22
            let ringWidth = (outer - inner) / Double(layout.maxRings)

            Canvas { ctx, _ in
                for arc in arcs {
                    let r0 = inner + Double(arc.ring) * ringWidth
                    let r1 = r0 + ringWidth - 1.5
                    guard let path = ringSegment(
                        center: center, inner: r0, outer: r1,
                        start: arc.start, end: arc.end) else { continue }

                    let isHovered = arc == hovered
                    ctx.fill(path, with: .color(color(for: arc, hovered: isHovered)))
                    if isHovered {
                        ctx.stroke(path, with: .color(.primary.opacity(0.7)), lineWidth: 1.5)
                    }
                }

                // Center label: the folder you are currently inside.
                let total = arena.onDisk(root)
                let text = Text(ByteFormat.string(total))
                    .font(.system(size: max(11, inner * 0.32), weight: .semibold))
                ctx.draw(text, at: center)
            }
            .contentShape(Rectangle())
            .onContinuousHover { phase in
                switch phase {
                case .active(let p):
                    let hit = SunburstLayout.hitTest(
                        arcs: arcs, point: p, center: center,
                        innerRadius: inner, ringWidth: ringWidth)
                    if hit != hovered {
                        hovered = hit
                        onHover(hit)
                    }
                case .ended:
                    hovered = nil
                    onHover(nil)
                }
            }
            .onTapGesture { p in
                guard let hit = SunburstLayout.hitTest(
                    arcs: arcs, point: p, center: center,
                    innerRadius: inner, ringWidth: ringWidth),
                    let node = hit.node, hit.isDirectory else { return }
                onDrill(node)
            }
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(accessibilitySummary)
        }
        .task(id: root) { arcs = layout.arcs(arena: arena, root: root) }
    }

    /// VoiceOver cannot read a Canvas, so the chart describes itself: the few
    /// biggest slices, which is the information the picture conveys.
    private var accessibilitySummary: String {
        let top = arcs.filter { $0.ring == 0 }.prefix(5)
            .map { "\($0.name), \(ByteFormat.string($0.bytes))" }
        return top.isEmpty
            ? "Empty chart"
            : "Disk usage chart. Largest items: " + top.joined(separator: "; ")
    }

    /// Hue by position, lightness by depth, so a folder and its contents read as
    /// a family and the outer rings recede.
    private func color(for arc: SunburstArc, hovered: Bool) -> Color {
        guard arc.node != nil else {
            return .gray.opacity(hovered ? 0.55 : 0.35)
        }
        let hue = (arc.start + arc.end) / 2 / (2 * .pi)
        let saturation = 0.55 - Double(arc.ring) * 0.07
        let brightness = 0.78 + Double(arc.ring) * 0.04
        return Color(hue: hue, saturation: max(0.2, saturation),
                     brightness: min(0.98, brightness))
            .opacity(hovered ? 1.0 : 0.9)
    }

    /// An annular wedge. Angles are clockwise from straight up, so they are
    /// rotated by -90° to match `Path.addArc`'s convention.
    private func ringSegment(
        center: CGPoint, inner: Double, outer: Double, start: Double, end: Double
    ) -> Path? {
        guard outer > inner, end > start else { return nil }
        let a0 = Angle(radians: start - .pi / 2)
        let a1 = Angle(radians: end - .pi / 2)
        var p = Path()
        p.addArc(center: center, radius: outer, startAngle: a0, endAngle: a1, clockwise: false)
        p.addArc(center: center, radius: inner, startAngle: a1, endAngle: a0, clockwise: true)
        p.closeSubpath()
        return p
    }
}

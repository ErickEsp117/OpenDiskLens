import SwiftUI
import AppKit

/// Keeps the window inside the screen it is actually on.
///
/// SwiftUI sizes a window from its content's ideal size, and controls like `Table`
/// and `List` report an ideal height of roughly `rowCount × rowHeight`. With a few
/// hundred rows that produced a window 2 636 pt tall on a 985 pt screen, positioned
/// at y = −1564: only a horizontal slice was ever visible, so the sidebar, the
/// breadcrumb and the table header all appeared to be missing when in fact they
/// were merely off-screen.
///
/// Three things that did not work, each verified by measurement:
///
/// - `.frame(maxHeight:)` on the content. The window exceeds its content by the
///   title bar and toolbar, so this still left the window 104 pt too tall.
/// - `.windowResizability(.contentMinSize)`. For a `Table` the ideal height *is*
///   the minimum, so there is nothing for it to clamp to.
/// - A one-shot clamp. SwiftUI resizes the window again on later layout passes.
///
/// Hence: poll briefly after launch, and keep watching for resizes.
struct WindowClamp: NSViewRepresentable {
    func makeCoordinator() -> Coordinator { Coordinator() }

    func makeNSView(context: Context) -> NSView {
        let view = ClampHostView()
        view.coordinator = context.coordinator
        return view
    }

    func updateNSView(_ view: NSView, context: Context) {}

    /// Learns about its window from AppKit rather than by polling for one.
    final class ClampHostView: NSView {
        weak var coordinator: Coordinator?

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            guard let window else { return }
            coordinator?.watch(window)
        }
    }

    @MainActor
    final class Coordinator {
        private weak var window: NSWindow?
        private var ticks = 0

        func watch(_ window: NSWindow) {
            guard self.window !== window else { return }
            self.window = window

            NotificationCenter.default.addObserver(
                forName: NSWindow.didResizeNotification, object: window, queue: .main
            ) { [weak self] _ in
                MainActor.assumeIsolated {
                    guard let self, let window = self.window else { return }
                    self.clamp(window)
                }
            }

            clamp(window)
            scheduleTick()
        }

        /// SwiftUI settles the window over several passes after launch, and a
        /// resize it performs itself does not always post didResize. Twenty ticks
        /// at 0.15 s covers the settling period and then stops.
        private func scheduleTick() {
            guard ticks < 20 else { return }
            ticks += 1
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.15) { [weak self] in
                guard let self, let window = self.window else { return }
                self.clamp(window)
                self.scheduleTick()
            }
        }

        /// The screen the window is really on: the one it overlaps most.
        ///
        /// `window.screen` and `NSScreen.main` both misreport here. On this
        /// two-display setup they named the 1920×1080 secondary, whose usable
        /// height is 1080 — so a 1072 pt window looked legal while hanging off the
        /// bottom of the 985 pt primary it was actually on.
        private func hostScreen(for window: NSWindow) -> NSScreen? {
            let frame = window.frame
            let best = NSScreen.screens.max { a, b in
                area(a.frame.intersection(frame)) < area(b.frame.intersection(frame))
            }
            return best ?? NSScreen.main
        }

        private func area(_ rect: NSRect) -> CGFloat {
            rect.isNull || rect.isEmpty ? 0 : rect.width * rect.height
        }

        private var isCorrecting = false

        func clamp(_ window: NSWindow) {
            guard let screen = hostScreen(for: window) else { return }
            let usable = screen.visibleFrame

            // maxSize alone does most of the work: NSWindow constrains setFrame to
            // it, so SwiftUI cannot grow the window past the screen in the first
            // place. Setting it is safe at any time.
            let cap = NSSize(width: usable.width, height: usable.height)
            if window.maxSize != cap { window.maxSize = cap }

            var frame = window.frame
            let tooBig = frame.height > usable.height + 1 || frame.width > usable.width + 1
            let outside = frame.minY < usable.minY - 1 || frame.maxY > usable.maxY + 1
                || frame.minX < usable.minX - 1 || frame.maxX > usable.maxX + 1
            guard tooBig || outside, !isCorrecting else { return }

            frame.size.width = min(frame.width, usable.width)
            frame.size.height = min(frame.height, usable.height)
            frame.origin.x = min(max(frame.minX, usable.minX), usable.maxX - frame.width)
            frame.origin.y = min(max(frame.minY, usable.minY), usable.maxY - frame.height)

            // Deferred, never inline.
            //
            // clamp() is reached from didResizeNotification, which AppKit posts
            // *inside* its constraint-update pass. Calling setFrame there re-enters
            // layout and AppKit throws — the app died with EXC_BREAKPOINT in
            // -[_NSSplitViewItemViewWrapper updateConstraints]. Hopping to the next
            // runloop turn puts the resize safely outside that pass.
            isCorrecting = true
            let corrected = frame
            DispatchQueue.main.async { [weak self] in
                defer { self?.isCorrecting = false }
                guard window.frame != corrected else { return }
                Diagnostics.note("clamp: \(Int(window.frame.height)) -> "
                                 + "\(Int(corrected.height)) on screen \(Int(usable.height))")
                window.setFrame(corrected, display: true)
            }
        }
    }
}

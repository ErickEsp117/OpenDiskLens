import Foundation

/// Why an app cannot be uninstalled.
public enum UninstallRefusal: Sendable, Equatable {
    case systemProtected
    case running(appName: String)

    public var message: String {
        switch self {
        case .systemProtected:
            return "This app is part of macOS and is protected by System Integrity "
                + "Protection. It cannot be removed."
        case .running(let name):
            return "\(name) is running. Quit it first so its files are not in use."
        }
    }
}

/// An auditable, reviewed-before-anything-happens uninstall.
///
/// The plan never deletes. It decides *what* would go and hands the list to
/// `Trasher`, which is the only code that moves anything — so the dangerous step
/// has exactly one implementation and one set of tests.
public struct UninstallPlan: Sendable {
    public let app: InstalledApp
    /// Every candidate, strongest confidence first. Includes items that are not
    /// selected, because hiding a `.name`-tier guess is how users end up with
    /// orphaned gigabytes they cannot find.
    public let leftovers: [Leftover]
    /// Paths ticked by default: the bundle plus `.exact`/`.vendor` leftovers.
    public let selected: Set<String>
    public let refusal: UninstallRefusal?

    public init(app: InstalledApp, leftovers: [Leftover]) {
        self.app = app
        self.leftovers = leftovers

        if app.isSystem {
            self.refusal = .systemProtected
        } else if app.isRunning {
            self.refusal = .running(appName: app.name)
        } else {
            self.refusal = nil
        }

        var preselected = Set<String>()
        if !app.isSystem {
            preselected.insert(Trasher.canonicalPath(app.bundlePath))
        }
        // Safety invariant 4: a low-confidence match is shown, never ticked.
        for leftover in leftovers where leftover.confidence.isPreselectable {
            preselected.insert(leftover.path)
        }
        self.selected = preselected
    }

    public var canProceed: Bool { refusal == nil }

    /// Bytes freed by the current selection, including the bundle.
    public func reclaimableBytes(selection: Set<String>? = nil) -> Int64 {
        let chosen = selection ?? selected
        var total: Int64 = 0
        if chosen.contains(Trasher.canonicalPath(app.bundlePath)) {
            total += app.bundleBytes
        }
        for leftover in leftovers where chosen.contains(leftover.path) {
            total += leftover.onDisk
        }
        return total
    }

    public func requiresAdmin(selection: Set<String>? = nil) -> Bool {
        let chosen = selection ?? selected
        return leftovers.contains { chosen.contains($0.path) && $0.requiresAdmin }
    }

    /// Turns the selection into queue items.
    ///
    /// Sizes come from the plan rather than a fresh `stat`: the numbers the user
    /// just agreed to are the numbers that get queued, so the confirmation total
    /// and the queue total can never disagree.
    public func removalItems(selection: Set<String>? = nil) -> [RemovalItem] {
        let chosen = selection ?? selected
        guard canProceed else { return [] }

        var items: [RemovalItem] = []
        let bundle = Trasher.canonicalPath(app.bundlePath)
        if chosen.contains(bundle) {
            items.append(RemovalItem(path: bundle, onDisk: app.bundleBytes))
        }
        for leftover in leftovers where chosen.contains(leftover.path) {
            items.append(RemovalItem(path: leftover.path, onDisk: leftover.onDisk,
                                     requiresAdmin: leftover.requiresAdmin))
        }
        return items
    }

    /// One line per item, for the confirmation sheet and for a log the user can
    /// check afterwards against what actually disappeared.
    public func auditLines(selection: Set<String>? = nil) -> [String] {
        let chosen = selection ?? selected
        var lines = ["Uninstall \(app.name)\(app.version.map { " \($0)" } ?? "")"]
        let bundle = Trasher.canonicalPath(app.bundlePath)
        if chosen.contains(bundle) {
            lines.append("  [app]   \(ByteFormat.string(app.bundleBytes))  \(bundle)")
        }
        for leftover in leftovers where chosen.contains(leftover.path) {
            let admin = leftover.requiresAdmin ? " (needs admin)" : ""
            lines.append("  [\(leftover.confidence.label)] "
                + "\(ByteFormat.string(leftover.onDisk))  \(leftover.path)"
                + "  — \(leftover.kind)\(admin)")
        }
        lines.append("  total: \(ByteFormat.string(reclaimableBytes(selection: chosen)))")
        return lines
    }
}

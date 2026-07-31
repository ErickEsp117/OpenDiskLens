import Foundation
import OpenDiskLensCore

/// `opendisklens-scan --apps [name]` — a read-only dry run of the uninstaller.
///
/// Exists so the riskiest feature can be inspected from a shell before any UI
/// exists to click. It prints what *would* be removed and never removes anything;
/// there is no flag to make it delete.
enum UninstallCLI {
    static func run(filter: String?) {
        let apps = AppInventory().scan()
        print("found \(apps.count) applications\n")

        if let filter {
            let matches = apps.filter {
                $0.name.localizedCaseInsensitiveContains(filter)
                    || ($0.bundleIdentifier ?? "").localizedCaseInsensitiveContains(filter)
            }
            guard !matches.isEmpty else {
                print("no application matches \"\(filter)\"")
                return
            }
            let index = LeftoverIndex()
            for app in matches { dryRun(app: app, index: index) }
            return
        }

        // Overview: biggest first, since that is the question being asked.
        let width = apps.prefix(25).map(\.name.count).max() ?? 10
        for app in apps.prefix(25) {
            let name = app.name.padding(toLength: width, withPad: " ", startingAt: 0)
            var tags: [String] = []
            if app.isSystem { tags.append("system") }
            if app.isRunning { tags.append("running") }
            if app.isAppStore { tags.append("app store") }
            if app.isElectron { tags.append("electron") }
            print("  \(name)  \(ByteFormat.string(app.bundleBytes).padding(toLength: 10, withPad: " ", startingAt: 0))"
                + "  \(app.bundleIdentifier ?? "—")"
                + (tags.isEmpty ? "" : "  [\(tags.joined(separator: ", "))]"))
        }
        print("\nRun with --apps <name> to see what uninstalling one would remove.")
    }

    private static func dryRun(app: InstalledApp, index: LeftoverIndex) {
        let plan = UninstallPlan(app: app, leftovers: index.leftovers(for: app))
        print(String(repeating: "─", count: 72))
        for line in plan.auditLines() { print(line) }

        if let refusal = plan.refusal {
            print("  REFUSED: \(refusal.message)")
        }
        let unselected = plan.leftovers.filter { !plan.selected.contains($0.path) }
        if !unselected.isEmpty {
            print("  not selected (shown for review):")
            for item in unselected {
                print("    [\(item.confidence.label)] \(ByteFormat.string(item.onDisk))  "
                    + "\(item.path)  — \(item.kind)")
            }
        }
        if plan.requiresAdmin() {
            print("  note: some items need an administrator password.")
        }
        print("  (dry run — nothing was removed)")
    }
}

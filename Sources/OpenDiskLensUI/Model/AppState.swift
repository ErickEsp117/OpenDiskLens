import SwiftUI
import Observation
import OpenDiskLensCore

/// Thread-safe cancellation flag handed to the engine.
///
/// `nonisolated` is load-bearing: this target is compiled with
/// `.defaultIsolation(MainActor.self)`, so without it the members would be
/// MainActor-isolated and the engine's worker threads — the only things that ever
/// read this — could not touch it.
nonisolated final class CancelFlag: @unchecked Sendable {
    private let lock = NSLock()
    private var cancelled = false
    var isCancelled: Bool {
        lock.lock(); defer { lock.unlock() }; return cancelled
    }
    func cancel() { lock.lock(); cancelled = true; lock.unlock() }
}

/// What the window is currently showing.
enum Pane: Hashable, CaseIterable {
    case explorer, biggestFiles, byKind, apps, queue

    var title: String {
        switch self {
        case .explorer: "Explorer"
        case .biggestFiles: "Biggest Files"
        case .byKind: "By Kind"
        case .apps: "Applications"
        case .queue: "Removal Queue"
        }
    }
    var symbol: String {
        switch self {
        case .explorer: "chart.pie"
        case .biggestFiles: "arrow.up.arrow.down"
        case .byKind: "square.grid.2x2"
        case .apps: "app.badge"
        case .queue: "trash"
        }
    }
}

enum ScanPhase: Equatable {
    case idle
    case scanning(ScanProgressSnapshot)
    case done
    case failed(String)
}

/// Plain value copy of engine progress, safe to hold in view state.
struct ScanProgressSnapshot: Equatable {
    var files: Int = 0
    var bytes: Int64 = 0
    var currentPath: String = ""
}

/// The single source of truth for the window.
///
/// Owns the scan, the current location in the tree, and the selection. The scan
/// itself runs on the engine's own threads; only whole finished snapshots and
/// throttled progress values ever cross onto the main actor, so the UI never
/// waits on the filesystem.
@Observable
@MainActor
final class AppState {
    var pane: Pane = .explorer
    var phase: ScanPhase = .idle

    /// The finished tree. Replaced wholesale, never mutated in place, so SwiftUI
    /// never observes a half-built tree.
    var result: ScanResult?

    /// Path from the scan root to the directory being shown. Empty means root.
    var location: [Int32] = []
    var selection: Set<Int32> = []

    var fdaStatus: FullDiskAccessStatus = .notBundled
    var scanRoot: String = NSHomeDirectory()

    // MARK: - Applications and removal

    var apps: [InstalledApp] = []
    var isLoadingApps = false
    var queue = RemovalQueue()
    /// The last completed move, kept so Undo has something to reverse.
    var lastTransaction: TrashTransaction?
    /// Items elevated removal declined to touch, with the reason.
    var adminRefusals: [AdminRefusal] = []
    /// True when the user dismissed the password panel.
    var adminCancelled = false
    var removalFailures: [TrashFailure] = []
    /// Result of the last one-step removal, so the UI can confirm what it freed
    /// and offer to undo it.
    var lastDirectRemoval: (count: Int, bytes: Int64)?

    private var cancelFlag: CancelFlag?

    init() {
        recheckPermissions()
        // Diagnostic runs must not depend on a view's .task firing — measured, it
        // did not — so the scan is kicked off from here instead.
        if Diagnostics.isEnabled {
            if let pane = Diagnostics.requestedPane { self.pane = pane }
            Diagnostics.note("AppState.init: diagnostics on, pane=\(self.pane)")
            startScan(path: Diagnostics.scanRoot)
        }
    }

    func recheckPermissions() {
        fdaStatus = FullDiskAccess().status()
    }

    // MARK: - Navigation

    var currentNode: Int32 { location.last ?? 0 }

    /// Children of the current directory, largest first.
    ///
    /// Sorting the current directory only — rather than materializing a whole
    /// 1.6M-node outline — is what keeps navigation instant. It also matches how
    /// deletion actually happens: in a flat list ordered by size.
    var currentChildren: [Int32] {
        guard let r = result else { return [] }
        return r.arena.children(currentNode)
            .sorted { r.arena.onDisk($0) > r.arena.onDisk($1) }
    }

    func enter(_ node: Int32) {
        guard let r = result, r.arena.isDirectory(node) else { return }
        location.append(node)
        selection.removeAll()
    }

    func goUp() {
        guard !location.isEmpty else { return }
        location.removeLast()
        selection.removeAll()
    }

    func goToBreadcrumb(index: Int) {
        guard index < location.count else { return }
        location = Array(location.prefix(index + 1))
        selection.removeAll()
    }

    func goToRoot() {
        location.removeAll()
        selection.removeAll()
    }

    /// Names from the scan root down to the current directory.
    var breadcrumb: [(node: Int32, name: String)] {
        guard let r = result else { return [] }
        return location.map { ($0, r.arena.name($0)) }
    }

    func displayName(_ node: Int32) -> String {
        guard let r = result else { return "" }
        return node == 0 ? (r.rootPath as NSString).lastPathComponent : r.arena.name(node)
    }

    func absolutePath(_ node: Int32) -> String {
        guard let r = result else { return "" }
        return node == 0 ? r.rootPath : r.arena.path(node, root: r.rootPath)
    }

    // MARK: - Scanning

    func startScan(path: String? = nil) {
        let target = path ?? scanRoot
        scanRoot = target
        cancelFlag?.cancel()

        let flag = CancelFlag()
        cancelFlag = flag
        phase = .scanning(ScanProgressSnapshot())
        result = nil
        location.removeAll()
        selection.removeAll()

        // Built here rather than inline so the @Sendable progress closure captures
        // only a weak reference, and every hop back onto the main actor is explicit.
        let relay: @Sendable (ScanProgressSnapshot) -> Void = { [weak self] snapshot in
            Task { @MainActor in
                guard let self, case .scanning = self.phase else { return }
                self.phase = .scanning(snapshot)
            }
        }

        Diagnostics.note("startScan -> \(target)")
        Task { [weak self] in
            let scanned = await Self.run(path: target, flag: flag, onProgress: relay)
            Diagnostics.note("scan returned: \(scanned.arena.count) nodes, "
                             + "\(scanned.totalFiles) files")
            guard let self else { return }
            if flag.isCancelled, scanned.arena.count <= 1 {
                self.phase = .idle
                return
            }
            self.result = scanned
            self.phase = .done
            self.recheckPermissions()
            Diagnostics.note("phase=.done, dumping")
            Diagnostics.dump(result: scanned, location: self.location,
                             currentNode: self.currentNode)
        }
    }

    func cancelScan() {
        cancelFlag?.cancel()
    }

    // MARK: - Applications

    /// Reads the installed applications once per launch.
    ///
    /// Each app costs an `Info.plist` read plus a size walk of its bundle, so this
    /// is seconds of blocking work for ~90 apps — off the main thread, and cached.
    func loadAppsIfNeeded() async {
        guard apps.isEmpty, !isLoadingApps else { return }
        isLoadingApps = true
        apps = await Self.onBackground { AppInventory().scan() }
        isLoadingApps = false
    }

    /// Builds an uninstall plan: what would go, and what is only a guess.
    func buildPlan(for app: InstalledApp) async -> UninstallPlan {
        await Self.onBackground {
            UninstallPlan(app: app, leftovers: LeftoverIndex().leftovers(for: app))
        }
    }

    // MARK: - Removal queue

    /// Stages items. The queue itself rejects duplicates and nested paths, so
    /// double-counting reclaimable bytes is impossible by construction.
    func enqueue(_ items: [RemovalItem]) {
        for item in items { _ = queue.add(item) }
        pane = .queue
    }

    /// Stages the current Explorer selection.
    func enqueueSelection() {
        guard let r = result else { return }
        let items = selection.map { node in
            RemovalItem(path: absolutePath(node), onDisk: r.arena.onDisk(node))
        }
        enqueue(items)
    }

    /// Set by the menu command; the Explorer watches it and raises the sheet.
    ///
    /// Routed through state rather than called directly because the confirmation
    /// lives in the view, and a menu command has no way to reach into it.
    var directTrashRequested = false

    func requestDirectTrash() {
        guard !selection.isEmpty else { return }
        directTrashRequested = true
    }

    /// What the current selection weighs, for a confirmation that names a number.
    var selectionSummary: (count: Int, bytes: Int64) {
        guard let r = result else { return (0, 0) }
        let bytes = selection.reduce(Int64(0)) { $0 + r.arena.onDisk($1) }
        return (selection.count, bytes)
    }

    /// Moves the current selection to the Trash in one step.
    ///
    /// Staging through the queue exists for building up a batch across several
    /// folders. For "this one file, right now" it was four steps — select, stage,
    /// switch pane, confirm — which is enough friction that people go to Finder
    /// instead, which is worse for them and pointless for us.
    ///
    /// Still the Trash, never `unlink`: one step should remove the ceremony, not
    /// the undo.
    func trashSelection() async {
        guard let r = result, !selection.isEmpty else { return }
        let paths = selection.map { absolutePath($0) }
        let sizes = Dictionary(uniqueKeysWithValues: selection.map {
            (absolutePath($0), r.arena.onDisk($0))
        })

        let transaction = await Trasher().trash(paths)
        lastTransaction = transaction
        removalFailures = transaction.failed

        let freed = transaction.moved.reduce(Int64(0)) { $0 + (sizes[$1.originalPath] ?? 0) }
        lastDirectRemoval = (count: transaction.moved.count, bytes: freed)

        selection.removeAll()
        if !transaction.moved.isEmpty { startScan() }
    }

    func dequeue(path: String) { _ = queue.remove(path: path) }

    func clearQueue() {
        queue = RemovalQueue()
        removalFailures = []
    }

    /// Moves everything staged to the Trash.
    ///
    /// `.workspaceThenFileManager` because this process has a main run loop:
    /// `NSWorkspace.recycle` is Finder's own path, and its per-item result map is
    /// what makes Undo real rather than a promise.
    func performRemoval() async {
        let paths = queue.paths
        guard !paths.isEmpty else { return }

        let transaction = await Trasher().trash(paths)
        lastTransaction = transaction
        removalFailures = transaction.failed

        // Only drop what actually moved; a failed item stays staged so the user
        // can see it and retry rather than silently losing track of it.
        for moved in transaction.moved { _ = queue.remove(path: moved.originalPath) }

        // The tree on screen no longer matches the disk.
        if !transaction.moved.isEmpty { startScan() }
    }

    /// What elevated removal would do, without asking for a password.
    ///
    /// The user sees this list *before* authenticating, so authenticating is a
    /// decision about a known set of files rather than a blank cheque.
    var adminPreview: (allowed: [String], refused: [AdminRefusal]) {
        AdminTrasher().vet(queue.paths.filter { path in
            queue.items.first { $0.path == path }?.requiresAdmin ?? false
        })
    }

    /// Removes the root-owned items in the queue after one password prompt.
    ///
    /// Runs on the main actor because `NSAppleScript` presents the authentication
    /// panel. Everything it can touch is vetted first — see `AdminTrasher`.
    func performAdminRemoval() async {
        let preview = adminPreview
        guard !preview.allowed.isEmpty else { return }

        let outcome = AdminTrasher().removeWithAdminRights(preview.allowed)
        adminRefusals = outcome.refused
        adminCancelled = outcome.cancelledByUser
        removalFailures = outcome.failed

        for moved in outcome.moved { _ = queue.remove(path: moved.originalPath) }

        // Merged into the same transaction the Undo button reads, so putting
        // things back works identically whether they needed a password or not.
        if !outcome.moved.isEmpty {
            let combined = (lastTransaction?.moved ?? []) + outcome.moved
            lastTransaction = TrashTransaction(moved: combined, failed: outcome.failed)
            startScan()
        }
    }

    func undoLastRemoval() async {
        guard let transaction = lastTransaction else { return }
        let failures = await Trasher().undo(transaction)
        removalFailures = failures
        lastTransaction = nil
        startScan()
    }

    /// Runs blocking work on a dispatch queue, never on the cooperative pool.
    private nonisolated static func onBackground<T: Sendable>(
        _ work: @escaping @Sendable () -> T
    ) async -> T {
        await withCheckedContinuation { continuation in
            DispatchQueue.global(qos: .userInitiated).async {
                continuation.resume(returning: work())
            }
        }
    }

    /// Bridges the blocking engine onto Swift concurrency.
    ///
    /// `getattrlistbulk` blocks, so the walk must stay off the cooperative pool —
    /// a blocked cooperative thread can starve the whole runtime. A dispatch queue
    /// plus a continuation keeps the boundary explicit.
    private nonisolated static func run(
        path: String,
        flag: CancelFlag,
        onProgress: @escaping @Sendable (ScanProgressSnapshot) -> Void
    ) async -> ScanResult {
        await withCheckedContinuation { continuation in
            // A dedicated thread, not DispatchQueue.global: scan() blocks its
            // caller while its own workers run, and stacking that on the shared
            // libdispatch pool is what deadlocked the app.
            let thread = Thread {
                let engine = ScanEngine()
                let result = engine.scan(
                    rootPath: path,
                    isCancelled: { flag.isCancelled },
                    onProgress: { p in
                        onProgress(ScanProgressSnapshot(
                            files: p.filesSeen, bytes: p.bytesSeen, currentPath: p.currentPath))
                    })
                continuation.resume(returning: result)
            }
            thread.name = "com.opendisklens.scan.driver"
            thread.stackSize = 1 << 20
            thread.start()
        }
    }
}

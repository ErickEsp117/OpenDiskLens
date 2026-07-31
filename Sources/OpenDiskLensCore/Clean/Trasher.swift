import AppKit
import Darwin
import Foundation

/// Where one item went when it was moved to the Trash.
///
/// The destination is *recorded*, never derived: the Trash renames on collision
/// (`f.bin`, `f 2.bin`, …), so the only thing that can find an item again is the
/// value the move itself handed back. Lose it and there is no undo.
public struct TrashedItem: Sendable, Hashable {
    /// Canonical path the item occupied before the move.
    public let originalPath: String
    /// Canonical path it occupies inside the Trash now.
    public let trashedPath: String

    public init(originalPath: String, trashedPath: String) {
        self.originalPath = originalPath
        self.trashedPath = trashedPath
    }
}

/// Why one item did not move, flattened into value types.
///
/// `NSError` is not `Sendable` and the batch runs on a dispatch queue, so the
/// three things a UI actually needs are copied out where the failure happens.
public struct TrashFailure: Sendable, Hashable {
    public let path: String
    public let domain: String
    public let code: Int
    /// Already localized by whoever produced the error; safe to show as-is.
    public let message: String

    public init(path: String, domain: String, code: Int, message: String) {
        self.path = path
        self.domain = domain
        self.code = code
        self.message = message
    }

    init(path: String, error: NSError) {
        self.init(path: path, domain: error.domain, code: error.code,
                  message: error.localizedDescription)
    }

    /// The volume has no Trash, so this item can never be deleted reversibly.
    ///
    /// `NSFeatureUnsupportedError` = 3328, FoundationErrors.h:41.
    public var isTrashUnsupported: Bool {
        domain == NSCocoaErrorDomain && code == NSFeatureUnsupportedError
    }
}

/// Why a volume cannot accept a move to the Trash.
///
/// No English lives here: Core reports the condition, the UI words it.
public enum TrashUnavailableReason: Sendable, Equatable {
    /// Mounted read-only — a disk image, a locked volume. Nothing can be written
    /// there at all, so there is no `.Trashes` to move into either.
    case readOnlyVolume
    /// The filesystem has no Trash concept: FAT32/exFAT sticks, most SMB and NFS
    /// shares.
    case volumeHasNoTrash
}

/// Whether the volume holding an item can accept a move to the Trash.
///
/// Probed *before* deletion is offered. Without the probe the user finds out at
/// the moment they press Delete — and since permanent deletion is deliberately
/// not implemented, the honest answer on those volumes is a differently worded
/// confirmation, not a quiet fallback to something worse.
public enum TrashCapability: Sendable, Equatable {
    case available
    case unsupported(TrashUnavailableReason)
    /// The probe itself failed: the path is gone, or the volume did not answer.
    /// Not the same as "no Trash" and must never be reported as if it were.
    case unknown(String)

    public var isAvailable: Bool { self == .available }
}

/// One completed batch of moves to the Trash, and everything `Trasher.undo`
/// needs to reverse it.
public struct TrashTransaction: Sendable {
    /// Items that moved, each with the place it landed.
    public let moved: [TrashedItem]
    /// Items that did not move, each with the reason. Nothing was lost here.
    public let failed: [TrashFailure]
    public let performedAt: Date

    public init(moved: [TrashedItem], failed: [TrashFailure], performedAt: Date = Date()) {
        self.moved = moved
        self.failed = failed
        self.performedAt = performedAt
    }

    /// True when the batch did nothing at all — no move to undo, no error to show.
    public var isEmpty: Bool { moved.isEmpty && failed.isEmpty }
}

/// Moves items to the Trash, and moves them back.
///
/// This is the only code in OpenDiskLens that removes anything, and it never removes
/// anything: there is no `unlink`, no `removeItem`, and no "empty the Trash"
/// (there is no public API for the last one, and it would contradict the
/// reversibility this type exists to provide). Deletion here always means a move
/// the user can reverse from Finder, or from `undo`.
///
/// `Trasher` applies no policy. It does not know what is protected, what belongs
/// to another user, or what SIP will refuse — callers pass only paths a
/// protection verdict has already cleared.
public struct Trasher: Sendable {
    /// Which mover to use.
    public enum Strategy: Sendable, Equatable {
        /// `NSWorkspace.recycle` for the whole batch, `FileManager.trashItem` for
        /// whatever it refuses. This is Finder's own path: same Trash, same
        /// rename-on-collision, same "Put Back". It **requires the main run loop
        /// to be running in a common mode** (NSWorkspace.h:87).
        case workspaceThenFileManager
        /// `FileManager.trashItem` only. Mandatory in a process with no main run
        /// loop — a CLI, a test harness — where recycle's completion handler
        /// never fires and an `await` on it would hang forever.
        case fileManagerOnly
    }

    /// Domain for the one failure OpenDiskLens itself reports.
    public static let errorDomain = "com.opendisklens.trasher"
    /// The move succeeded but reported no destination, so it cannot be undone.
    public static let errorDestinationUnknown = 1

    public var strategy: Strategy

    public init(strategy: Strategy = .workspaceThenFileManager) {
        self.strategy = strategy
    }

    // MARK: - Deleting

    /// Moves every path in `paths` to the Trash.
    ///
    /// `async` is load-bearing, not fashion. `NSWorkspace.recycle` is
    /// callback-based and needs the main run loop; `trashItem` and `moveItem` are
    /// blocking syscalls that must not sit on Swift's cooperative pool. Both are
    /// therefore driven from here and awaited.
    ///
    /// Never throws. A batch where item 7 of 30 fails must still move the other
    /// 29 and report exactly which one failed, so failures are values in the
    /// returned transaction.
    public func trash(_ paths: [String]) async -> TrashTransaction {
        let targets = Self.canonicalUnique(paths)
        guard !targets.isEmpty else { return TrashTransaction(moved: [], failed: []) }

        // Between the old name disappearing and the new one appearing there is a
        // window; a SIGKILL inside it loses the file with no trace for the user.
        // Sudden termination stays disabled across the whole batch, fallback
        // included, and the counter is balanced on every exit path.
        let process = ProcessInfo.processInfo
        process.disableSuddenTermination()
        defer { process.enableSuddenTermination() }

        var moved: [TrashedItem] = []
        let remaining: [String]

        if strategy == .workspaceThenFileManager {
            let landed = await Self.recycle(targets)
            moved = targets.compactMap { path in
                landed[path].map { TrashedItem(originalPath: path, trashedPath: $0) }
            }
            remaining = targets.filter { landed[$0] == nil }
        } else {
            remaining = targets
        }

        // Retried one at a time on purpose: recycle reports a single error for the
        // whole batch, while `trashItem` reports the real per-item reason — which
        // is what tells a trash-less volume apart from a permission problem.
        let outcome = await Self.onBlockingQueue { Self.trashEachItem(remaining) }
        moved.append(contentsOf: outcome.moved)
        return TrashTransaction(moved: moved, failed: outcome.failed)
    }

    // MARK: - Undoing

    /// Puts a transaction's items back where they came from.
    ///
    /// Per-item results again: if one original directory has since been deleted,
    /// the other nineteen items must still go home. The Trash always lives on the
    /// same volume as what it holds, so each of these is a rename, not a copy.
    ///
    /// Nothing is ever overwritten — `moveItem` fails when the original name is
    /// occupied again, which is exactly right: undo must not destroy whatever now
    /// sits at that path.
    public func undo(_ transaction: TrashTransaction) async -> [TrashFailure] {
        let items = transaction.moved
        guard !items.isEmpty else { return [] }

        let process = ProcessInfo.processInfo
        process.disableSuddenTermination()
        defer { process.enableSuddenTermination() }

        return await Self.onBlockingQueue { Self.restore(items) }
    }

    // MARK: - Capability

    /// Whether the volume holding `path` can accept a move to the Trash.
    ///
    /// Uses the same lookup `trashItem` performs internally
    /// (`URLForDirectory:inDomain:appropriateForURL:create:`,
    /// NSFileManager.h:127) with `create: false`, so it fails in the same places
    /// without creating a `.Trashes` folder anywhere and without the user having
    /// committed to anything.
    ///
    /// Blocking: a stale SMB mount can take seconds to answer. Call it off the
    /// main thread, and never on the cooperative pool.
    public static func trashCapability(forItemAt path: String) -> TrashCapability {
        let target = URL(filePath: canonicalPath(path))

        // Worth naming separately from "no Trash": for a read-only mount the
        // user's fix is to unlock or copy elsewhere, not to accept a permanent
        // delete they are never going to be offered.
        if let readOnly = try? target.resourceValues(forKeys: [.volumeIsReadOnlyKey])
            .volumeIsReadOnly, readOnly {
            return .unsupported(.readOnlyVolume)
        }

        do {
            _ = try FileManager.default.url(for: .trashDirectory, in: .userDomainMask,
                                            appropriateFor: target, create: false)
            return .available
        } catch {
            let error = error as NSError
            if error.domain == NSCocoaErrorDomain, error.code == NSFeatureUnsupportedError {
                return .unsupported(.volumeHasNoTrash)
            }
            return .unknown(error.localizedDescription)
        }
    }

    // MARK: - Canonical paths

    /// Canonical absolute path: every *parent* component resolved through
    /// `realpath(3)`, the last component left exactly as written.
    ///
    /// Both halves matter. Resolving the parents is what makes `/tmp/a/../a/f`,
    /// `/private/tmp/a/f` and a path through a symlinked home one identity rather
    /// than three, and it is what safety invariant 2 requires before any verdict
    /// is trusted. Leaving the leaf alone is what stops us deleting the wrong
    /// file: `realpath` of a selected symlink returns its *target*, and the user
    /// picked the alias — which is also what Finder moves.
    ///
    /// `URL.resolvingSymlinksInPath` is not used: it strips a leading `/private`,
    /// yielding a path that merely resolves to the same file. Useless as identity.
    ///
    /// Known limit: `realpath` reports the on-disk spelling of what it resolves,
    /// so on a case-insensitive volume two spellings of a *parent* collapse but
    /// two spellings of the leaf do not. Paths coming from a scan are already in
    /// the on-disk spelling.
    public static func canonicalPath(_ path: String) -> String {
        let clipped = withoutTrailingSlashes(path)
        guard let slash = clipped.lastIndex(of: "/") else {
            // Single relative component: only `realpath` knows the working
            // directory it hangs off.
            return resolved(clipped) ?? clipped
        }
        let leaf = String(clipped[clipped.index(after: slash)...])
        // "", "." and ".." name a directory, not a leaf we must protect from
        // being followed, so the whole path can be resolved.
        if leaf.isEmpty || leaf == "." || leaf == ".." {
            return resolvingDeepestExisting(clipped, tail: [])
        }
        let parent = slash == clipped.startIndex ? "/" : String(clipped[clipped.startIndex..<slash])
        return resolvingDeepestExisting(parent, tail: [leaf])
    }

    /// `realpath(3)` on the deepest ancestor of `directory` that still exists,
    /// with everything below it re-attached unresolved.
    ///
    /// A parent that has since been deleted must not change an item's identity.
    /// Two cases make this concrete: the queue can hold something whose folder
    /// was removed a moment ago, and after a move `recycle`'s result is matched
    /// back to the item by exactly this key — by which time the leaf, and
    /// possibly more, is gone. Falling back to the path as written would mint a
    /// second identity for one file (`/var/folders/…` beside
    /// `/private/var/folders/…`) and the match would silently miss.
    private static func resolvingDeepestExisting(_ directory: String, tail: [String]) -> String {
        var below = tail
        var current = directory
        while true {
            if let real = resolved(current) {
                let suffix = below.reversed().joined(separator: "/")
                if suffix.isEmpty { return real }
                return real == "/" ? "/" + suffix : real + "/" + suffix
            }
            guard let slash = current.lastIndex(of: "/") else {
                // Nothing in the chain exists. Stays lexical, but stays stable:
                // the same input must always produce the same identity.
                below.append(current)
                return below.reversed().joined(separator: "/")
            }
            below.append(String(current[current.index(after: slash)...]))
            current = slash == current.startIndex ? "/" : String(current[current.startIndex..<slash])
        }
    }

    /// `realpath(3)`. Nil when the path does not exist.
    private static func resolved(_ path: String) -> String? {
        guard let buffer = Darwin.realpath(path, nil) else { return nil }
        defer { free(buffer) }
        return String(cString: buffer)
    }

    /// `/a/b/` and `/a/b` are one directory, and `recycle` may hand back either.
    /// The root is left alone: `/` is not a trailing slash.
    static func withoutTrailingSlashes(_ path: String) -> String {
        var p = path
        while p.count > 1, p.hasSuffix("/") { p.removeLast() }
        return p
    }

    /// Canonicalizes and de-duplicates, preserving the caller's order.
    ///
    /// Two spellings of one file must not be moved twice: the second move would
    /// fail confusingly, and in the transaction both would claim the same undo.
    static func canonicalUnique(_ paths: [String]) -> [String] {
        var seen = Set<String>()
        var unique: [String] = []
        unique.reserveCapacity(paths.count)
        for path in paths {
            let canonical = canonicalPath(path)
            if seen.insert(canonical).inserted { unique.append(canonical) }
        }
        return unique
    }

    // MARK: - The two movers

    /// `NSWorkspace.recycle` as an async call, keyed by canonical path.
    ///
    /// AppKit delivers the completion on the queue that made the call and needs
    /// the main run loop in a common mode (NSWorkspace.h:83-87), so the call is
    /// issued on the main queue. The dictionary it returns maps each original URL
    /// to its new URL in the Trash — the only source of a real undo. Items it
    /// could not move are simply absent, which is what drives the retry.
    private static func recycle(_ paths: [String]) async -> [String: String] {
        let urls = paths.map { URL(filePath: $0) }
        return await withCheckedContinuation { continuation in
            DispatchQueue.main.async {
                NSWorkspace.shared.recycle(urls) { newURLs, _ in
                    // The error describes the batch as a whole, too coarse to pin
                    // on one item; the per-item retry produces the real reason.
                    var landed: [String: String] = [:]
                    for (from, to) in newURLs {
                        landed[canonicalPath(from.path(percentEncoded: false))] =
                            withoutTrailingSlashes(to.path(percentEncoded: false))
                    }
                    continuation.resume(returning: landed)
                }
            }
        }
    }

    private struct BatchOutcome: Sendable {
        var moved: [TrashedItem] = []
        var failed: [TrashFailure] = []
    }

    /// `FileManager.trashItem` per item (NSFileManager.h:215). Blocking.
    private static func trashEachItem(_ paths: [String]) -> BatchOutcome {
        var outcome = BatchOutcome()
        let manager = FileManager.default
        for path in paths {
            var resulting: NSURL?
            do {
                try manager.trashItem(at: URL(filePath: path), resultingItemURL: &resulting)
            } catch {
                outcome.failed.append(TrashFailure(path: path, error: error as NSError))
                continue
            }
            guard let destination = resulting as URL? else {
                // It moved, but nowhere we can name, so it cannot be put back.
                // Reported as a failure rather than recorded as a reversible
                // move: promising an undo we cannot perform is the worse lie.
                outcome.failed.append(TrashFailure(
                    path: path, domain: errorDomain, code: errorDestinationUnknown,
                    message: "Moved to the Trash, but its new location was not "
                        + "reported, so it cannot be put back automatically."))
                continue
            }
            outcome.moved.append(TrashedItem(
                originalPath: path,
                trashedPath: withoutTrailingSlashes(destination.path(percentEncoded: false))))
        }
        return outcome
    }

    /// Renames each item back to where it came from. Blocking.
    private static func restore(_ items: [TrashedItem]) -> [TrashFailure] {
        var failed: [TrashFailure] = []
        let manager = FileManager.default
        // Shortest original path first, so a restored parent directory exists
        // before anything that belongs inside it is moved back into it.
        for item in items.sorted(by: { $0.originalPath.count < $1.originalPath.count }) {
            do {
                try manager.moveItem(at: URL(filePath: item.trashedPath),
                                     to: URL(filePath: item.originalPath))
            } catch {
                failed.append(TrashFailure(path: item.trashedPath, error: error as NSError))
            }
        }
        return failed
    }

    /// Runs blocking filesystem work on a dispatch queue and awaits the result.
    ///
    /// `trashItem` and `moveItem` block; blocking a cooperative thread can starve
    /// the whole Swift concurrency runtime.
    private static func onBlockingQueue<T: Sendable>(
        _ work: @escaping @Sendable () -> T
    ) async -> T {
        await withCheckedContinuation { continuation in
            DispatchQueue.global(qos: .userInitiated).async {
                continuation.resume(returning: work())
            }
        }
    }
}

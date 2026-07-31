import Darwin
import Foundation

public struct ScanOptions: Sendable {
    /// Follow into other mounted volumes. Off by default: a scan of `/` that
    /// wanders into `/Volumes` can count an entire second system.
    public var crossMounts = false
    /// Directories never descended into, by absolute path.
    public var skipPaths: Set<String>
    /// Worker threads for the parallel phase. 0 means "decide automatically".
    ///
    /// Metadata reads on APFS are latency-bound, not CPU-bound — a serial walk
    /// of a 1.4M-file home spends most of its wall time blocked with one request
    /// outstanding. A handful of threads keeps the device queue busy; many more
    /// only add contention.
    public var workers: Int = 0
    /// Depth at which the tree is cut into parallel work units. Depth 2 under a
    /// home directory yields hundreds of units, which balances far better than
    /// the ~30 wildly uneven top-level folders.
    public var splitDepth: Int = 2

    public init(crossMounts: Bool = false, skipPaths: Set<String>? = nil,
                workers: Int = 0, splitDepth: Int = 2) {
        self.crossMounts = crossMounts
        self.skipPaths = skipPaths ?? ScanOptions.defaultSkips
        self.workers = workers
        self.splitDepth = splitDepth
    }

    var resolvedWorkers: Int {
        workers > 0 ? workers : max(2, min(6, ProcessInfo.processInfo.activeProcessorCount / 2))
    }

    /// Paths that break a naive walk.
    ///
    /// `/System/Volumes/Data` is a firmlink back to the same volume as `/`, so it
    /// has the *same* `st_dev` and no device check can catch it — descending
    /// there double-counts the entire disk. `/System/Volumes/Data/home` and
    /// `/net` are autofs triggers that block for many seconds each. `/dev` is
    /// device nodes. `/private/var/vm` is swap.
    public static let defaultSkips: Set<String> = [
        "/System/Volumes/Data",
        "/System/Volumes/Preboot",
        "/System/Volumes/Update",
        "/System/Volumes/VM",
        "/System/Volumes/xarts",
        "/System/Volumes/iSCPreboot",
        "/System/Volumes/Hardware",
        "/System/Volumes/Data/home",
        "/dev",
        "/net",
        "/home",
        "/private/var/vm",
    ]
}

public struct ScanProgress: Sendable {
    public var filesSeen: Int
    public var bytesSeen: Int64
    public var currentPath: String
}

/// What happened when we tried to open the scan target itself.
///
/// Distinguishing these matters more than it looks. Reporting a missing folder as
/// "unreadable — Full Disk Access?" sends the user to grant sweeping permissions
/// for a path that was never there, and reporting a *file* as an empty folder is
/// simply a wrong answer to a reasonable question.
public enum ScanRootStatus: Sendable, Equatable {
    case ok
    /// Nothing exists at that path.
    case notFound
    /// It exists and was measured, but it is a file, not a directory.
    case notADirectory
    /// It exists and is a directory, but we were refused. This is the only case
    /// where Full Disk Access is the right thing to suggest.
    case permissionDenied

    public var isFailure: Bool { self != .ok && self != .notADirectory }

    public var message: String? {
        switch self {
        case .ok: nil
        case .notFound: "No such file or folder."
        case .notADirectory: "That is a file, not a folder — showing its own size."
        case .permissionDenied:
            "Permission denied. Granting Full Disk Access would let OpenDiskLens read this."
        }
    }
}

public struct ScanResult: Sendable {
    public var arena: NodeArena
    public var rootPath: String
    /// Directories we could not open. Almost always missing Full Disk Access.
    public var deniedPaths: [String]
    /// Additional names for inodes already counted, so each is counted once.
    public var hardLinksDeduped: Int
    /// Directories not descended into: skip list, or a mount boundary.
    public var boundariesSkipped: [String]
    public var elapsed: TimeInterval
    public var workersUsed: Int
    /// Why the scan target could or could not be opened.
    public var rootStatus: ScanRootStatus = .ok

    public var totalOnDisk: Int64 { arena.count > 0 ? arena.onDisk(0) : 0 }
    public var totalLogical: Int64 { arena.count > 0 ? arena.logical(0) : 0 }
    public var totalFiles: Int32 { arena.count > 0 ? arena.fileCount(0) : 0 }
}

/// Identity of a file for hard-link deduplication.
///
/// Hard links are one inode reachable under several names; counting each name
/// inflates totals and promises space that freeing them would not return. APFS
/// *clones* are a different problem — each clone has its own inode, so this key
/// cannot catch them; that needs `ATTR_CMNEXT_PRIVATESIZE`.
struct FileIdentity: Hashable {
    let dev: Int32
    let ino: UInt64
}

/// Hard-link identities shared across worker threads.
///
/// A hard link whose two names live in different work units would otherwise be
/// counted twice. The lock is only taken for entries with `linkCount > 1`, which
/// is a small minority of files, so contention stays negligible.
final class SharedLinkSet: @unchecked Sendable {
    private let lock = NSLock()
    private var seen = Set<FileIdentity>()

    /// True if this inode had already been counted.
    func testAndInsert(_ id: FileIdentity) -> Bool {
        lock.lock()
        defer { lock.unlock() }
        return !seen.insert(id).inserted
    }
}

/// Hands out work-unit indices to the worker threads.
private final class WorkCounter: @unchecked Sendable {
    private let lock = NSLock()
    private var next = 0
    private let limit: Int
    init(limit: Int) { self.limit = limit }

    /// Next index, or nil when the queue is drained.
    func claim() -> Int? {
        lock.lock()
        defer { lock.unlock() }
        guard next < limit else { return nil }
        defer { next += 1 }
        return next
    }
}

/// Hands finished subtrees from the workers to the grafting thread.
///
/// Deliberately a *drainable queue* rather than an array of every result: holding
/// all subtree arenas until the workers finish pushed peak RSS on a 1.4M-file home
/// to 1.1 GB, versus 142 MB for the final tree. The consumer drains and grafts as
/// results arrive, so only the in-flight subtrees are ever resident.
private final class ResultQueue: @unchecked Sendable {
    private let lock = NSLock()
    private var ready: [(index: Int, output: ScanEngine.WalkOutput)] = []

    func put(_ value: ScanEngine.WalkOutput, at i: Int) {
        lock.lock()
        ready.append((i, value))
        lock.unlock()
    }

    /// Removes and returns everything finished so far.
    func drain() -> [(index: Int, output: ScanEngine.WalkOutput)] {
        lock.lock()
        defer { ready.removeAll(keepingCapacity: true); lock.unlock() }
        return ready
    }
}

/// Mutable counters shared with the progress reporter.
final class ProgressBox: @unchecked Sendable {
    private let lock = NSLock()
    private(set) var files = 0
    private(set) var bytes: Int64 = 0
    private(set) var path = ""

    func add(files f: Int, bytes b: Int64, path p: String) {
        lock.lock()
        files += f; bytes += b; path = p
        lock.unlock()
    }
    func snapshot() -> ScanProgress {
        lock.lock()
        defer { lock.unlock() }
        return ScanProgress(filesSeen: files, bytesSeen: bytes, currentPath: path)
    }
}

public struct ScanEngine: Sendable {
    public var options: ScanOptions
    public init(options: ScanOptions = ScanOptions()) { self.options = options }

    /// Walks `rootPath` and returns the whole tree.
    ///
    /// Two phases: a shallow serial walk down to `splitDepth` that produces the
    /// spine of the tree plus a list of subtrees still to do, then those subtrees
    /// scanned concurrently on dedicated threads and grafted back in.
    ///
    /// The threads are `Thread`/libdispatch, deliberately *not* Swift's
    /// cooperative pool: `getattrlistbulk` blocks, and blocking a cooperative
    /// thread can starve the whole concurrency runtime.
    public func scan(
        rootPath: String,
        // Escaping because worker threads poll it; @Sendable because they are on
        // different threads. Cancellation is cooperative — a worker finishes the
        // directory it is inside, then stops.
        isCancelled: @escaping @Sendable () -> Bool = { false },
        onProgress: ((ScanProgress) -> Void)? = nil
    ) -> ScanResult {
        let started = Date()
        let root = URL(filePath: rootPath).standardizedFileURL.path(percentEncoded: false)
        let links = SharedLinkSet()
        let progress = ProgressBox()

        // Phase 1 — shallow spine, serial. Cheap: one directory per level.
        var top = walk(root: root, maxDepth: options.splitDepth, links: links,
                       progress: progress, isCancelled: isCancelled)

        let workerCount = min(options.resolvedWorkers, max(1, top.pending.count))

        // Phase 2 — subtrees in parallel, grafted as they land so that only the
        // in-flight ones stay resident.
        if !top.pending.isEmpty, !isCancelled() {
            let pending = top.pending
            let counter = WorkCounter(limit: pending.count)
            let queue = ResultQueue()
            let engine = self

            // Dedicated threads, NOT DispatchQueue.global.
            //
            // This driver blocks while the workers run. Put the workers on the
            // shared libdispatch pool and the driver is itself occupying one of its
            // threads, so a caller that already invoked scan() from a pool thread
            // deadlocks: measured in the app, a scan sat at 0% CPU forever and the
            // window never left "Scanning…". The CLI never hit it because there
            // scan() runs on the main thread. Owning the threads removes the shared
            // resource the deadlock needs.
            let finished = DispatchSemaphore(value: 0)
            for index in 0..<workerCount {
                let thread = Thread {
                    while let i = counter.claim() {
                        if isCancelled() { break }
                        queue.put(engine.walk(
                            root: pending[i].path, maxDepth: .max, links: links,
                            progress: progress, isCancelled: isCancelled), at: i)
                    }
                    finished.signal()
                }
                thread.name = "com.opendisklens.scan.worker.\(index)"
                // The walk is iterative and allocates its arena on the heap, so a
                // small stack is plenty and keeps six workers cheap.
                thread.stackSize = 512 * 1024
                thread.start()
            }

            // Grafting happens here, on one thread, while the workers keep
            // scanning. Order does not matter: every pending node is grafted
            // under its own parent and no two overlap. Progress is reported from
            // here too, so no worker ever touches the UI.
            func drainAndGraft() {
                for (i, sub) in queue.drain() {
                    top.arena.graft(sub.arena, under: pending[i].node)
                    top.denied.append(contentsOf: sub.denied)
                    top.boundaries.append(contentsOf: sub.boundaries)
                    top.deduped += sub.deduped
                }
            }

            // Graft on this thread as results land, so only the in-flight subtrees
            // are ever resident, and report progress between drains.
            var completed = 0
            while completed < workerCount {
                if finished.wait(timeout: .now() + 0.05) == .success { completed += 1 }
                drainAndGraft()
                onProgress?(progress.snapshot())
            }
            drainAndGraft()
        }

        // Phase 3 — aggregate the whole tree exactly once, bottom-up.
        top.arena.aggregate()

        return ScanResult(arena: top.arena, rootPath: root, deniedPaths: top.denied,
                          hardLinksDeduped: top.deduped, boundariesSkipped: top.boundaries,
                          elapsed: Date().timeIntervalSince(started),
                          workersUsed: workerCount,
                          rootStatus: top.rootStatus)
    }

    // MARK: - The walk

    struct PendingDir {
        let node: Int32
        let path: String
    }

    struct WalkOutput {
        var arena: NodeArena
        var denied: [String]
        var boundaries: [String]
        var deduped: Int
        var pending: [PendingDir]
        var rootStatus: ScanRootStatus = .ok
    }

    /// Depth-first walk, iterative.
    ///
    /// The open-descriptor set is bounded by tree *depth* (a few dozen) rather
    /// than by the number of directories, so neither a wide tree nor a
    /// pathologically nested one can exhaust descriptors or the stack.
    ///
    /// Stops at `maxDepth`, recording the directories it did not enter in
    /// `pending` so a caller can farm them out.
    func walk(
        root: String, maxDepth: Int, links: SharedLinkSet,
        progress: ProgressBox, isCancelled: @Sendable () -> Bool
    ) -> WalkOutput {
        var arena = NodeArena()
        arena.reserve(1 << 14)
        var denied: [String] = []
        var boundaries: [String] = []
        var pending: [PendingDir] = []
        var deduped = 0
        var localFiles = 0
        var localBytes: Int64 = 0

        arena.append(parent: -1, name: root, objType: .directory, flags: 0,
                     modTime: 0, accTime: 0, onDisk: 0, logical: 0)

        let rootFD = BulkEnumerator.openDirectory(path: root)
        guard rootFD >= 0 else {
            // Work out *why* before blaming permissions. lstat succeeds for a file
            // we can perfectly well measure, and fails outright when nothing is there.
            var st = stat()
            let status: ScanRootStatus
            if lstat(root, &st) != 0 {
                status = .notFound
            } else if st.st_mode & S_IFMT != S_IFDIR {
                // A file: report its real size rather than an empty folder.
                arena.setRootFileSize(onDisk: Int64(st.st_blocks) * 512,
                                      logical: Int64(st.st_size))
                status = .notADirectory
            } else {
                denied.append(root)
                status = .permissionDenied
            }
            return WalkOutput(arena: arena, denied: denied, boundaries: boundaries,
                              deduped: deduped, pending: pending, rootStatus: status)
        }
        let rootDev = Self.deviceID(ofFD: rootFD)

        struct Frame {
            let fd: Int32
            let node: Int32
            let path: String
            let depth: Int
            var cursor: Int32
            var childEnd: Int32
        }

        func enumerateChildren(into frame: inout Frame) {
            let firstChild = Int32(arena.count)
            var added: Int32 = 0

            let err = BulkEnumerator.enumerate(fd: frame.fd) { entry in
                switch entry.objType {
                case .symlink:
                    // Recorded, never followed: a symlink to / would turn a
                    // folder scan into an unbounded walk of the whole machine.
                    arena.append(parent: frame.node, name: entry.name, objType: .symlink,
                                 flags: entry.flags, modTime: entry.modTime,
                                 accTime: entry.accTime, onDisk: 0, logical: 0)
                case .directory:
                    arena.append(parent: frame.node, name: entry.name, objType: .directory,
                                 flags: entry.flags, modTime: entry.modTime,
                                 accTime: entry.accTime, onDisk: 0, logical: 0)
                default:
                    var onDisk = entry.allocSize
                    var logical = entry.logicalSize
                    if entry.linkCount > 1 {
                        let id = FileIdentity(dev: entry.devID, ino: entry.fileID)
                        if links.testAndInsert(id) {
                            // Another name for an inode already counted. Still a
                            // real, selectable entry, so it is listed with its
                            // true type — it just frees nothing when deleted.
                            deduped += 1
                            onDisk = 0
                            logical = 0
                        }
                    }
                    arena.append(parent: frame.node, name: entry.name, objType: entry.objType,
                                 flags: entry.flags, modTime: entry.modTime,
                                 accTime: entry.accTime, onDisk: onDisk, logical: logical)
                    localFiles += 1
                    localBytes += onDisk
                }
                added += 1
            }

            if err != 0, err != ENOENT { denied.append(frame.path) }
            arena.setChildren(of: frame.node, first: firstChild, count: added)
            frame.cursor = firstChild
            frame.childEnd = firstChild + added
        }

        var stack: [Frame] = [
            Frame(fd: rootFD, node: 0, path: root, depth: 0, cursor: 0, childEnd: 0)
        ]
        enumerateChildren(into: &stack[0])

        var sinceReport = 0
        while !stack.isEmpty {
            if isCancelled() { break }
            let top = stack.count - 1

            if stack[top].cursor >= stack[top].childEnd {
                Darwin.close(stack[top].fd)
                stack.removeLast()
                continue
            }

            let child = stack[top].cursor
            stack[top].cursor += 1
            guard arena.isDirectory(child) else { continue }

            let childName = arena.name(child)
            let parentPath = stack[top].path
            let childPath = parentPath == "/" ? "/" + childName : parentPath + "/" + childName

            if options.skipPaths.contains(childPath) {
                boundaries.append(childPath)
                continue
            }

            let childDepth = stack[top].depth + 1
            if childDepth > maxDepth {
                pending.append(PendingDir(node: child, path: childPath))
                continue
            }

            let fd = BulkEnumerator.openChildDirectory(parent: stack[top].fd, name: childName)
            if fd < 0 {
                denied.append(childPath)
                continue
            }
            if !options.crossMounts, Self.deviceID(ofFD: fd) != rootDev {
                boundaries.append(childPath)
                Darwin.close(fd)
                continue
            }

            var frame = Frame(fd: fd, node: child, path: childPath, depth: childDepth,
                              cursor: 0, childEnd: 0)
            enumerateChildren(into: &frame)
            stack.append(frame)

            sinceReport += 1
            if sinceReport >= 64 {
                progress.add(files: localFiles, bytes: localBytes, path: childPath)
                localFiles = 0; localBytes = 0; sinceReport = 0
            }
        }

        progress.add(files: localFiles, bytes: localBytes, path: root)
        for frame in stack { Darwin.close(frame.fd) }

        return WalkOutput(arena: arena, denied: denied, boundaries: boundaries,
                          deduped: deduped, pending: pending)
    }

    /// `st_dev` of an open descriptor, to notice we have walked onto another
    /// volume. Necessary but not sufficient — see `defaultSkips`.
    private static func deviceID(ofFD fd: Int32) -> Int32 {
        var st = stat()
        guard fstat(fd, &st) == 0 else { return -1 }
        return st.st_dev
    }
}

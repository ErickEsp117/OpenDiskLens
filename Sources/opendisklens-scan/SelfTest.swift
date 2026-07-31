import Foundation
import OpenDiskLensCore

/// End-to-end exercise of the deletion path against real files on the real disk.
///
/// Unit tests already cover this logic, but they run in a temp directory that the
/// harness owns. This drives the same code the app's Remove button drives, on
/// files in the user's own home, and then puts them back — which is the only way
/// to find out whether Trash and undo behave here, on this volume, for this user.
///
/// It creates everything it touches. It never takes a path from the caller, so
/// there is no argument that could point it at real data.
enum SelfTest {

    static func runTrashCycle() -> Int32 {
        let stamp = Int(Date().timeIntervalSince1970)
        let root = URL(filePath: NSHomeDirectory())
            .appending(path: "OpenDiskLens-prueba-\(stamp)")
        let fm = FileManager.default

        print("OpenDiskLens self-test — Trash and undo, on real files")
        print("")

        // 1. Create disposable files.
        let files = [
            ("uno.bin", 2_000_000),
            ("dos.bin", 5_000_000),
            ("sub/tres.bin", 1_000_000),
        ]
        do {
            for (relative, bytes) in files {
                let url = root.appending(path: relative)
                try fm.createDirectory(at: url.deletingLastPathComponent(),
                                       withIntermediateDirectories: true)
                try Data(count: bytes).write(to: url)
            }
        } catch {
            print("could not create the test files: \(error.localizedDescription)")
            return 1
        }
        print("1. created \(root.path(percentEncoded: false))")
        for (relative, bytes) in files {
            print("     \(relative)  \(ByteFormat.string(Int64(bytes)))")
        }

        // 2. Measure them the way the app does.
        let scan = ScanEngine().scan(rootPath: root.path(percentEncoded: false))
        print("")
        print("2. scanned: \(scan.totalFiles) files, \(ByteFormat.string(scan.totalOnDisk))")

        // 3. Check the volume can even accept a move to the Trash.
        let capability = Trasher.trashCapability(forItemAt: root.path(percentEncoded: false))
        print("")
        print("3. Trash capability: \(capability)")
        guard capability.isAvailable else {
            print("   this volume has no Trash — refusing to continue")
            try? fm.removeItem(at: root)
            return 1
        }

        // 4. Stage them through the same queue the UI fills.
        var queue = RemovalQueue()
        let paths = files.map { root.appending(path: $0.0).path(percentEncoded: false) }
        for path in paths {
            var size = Int64(0)
            if let attrs = try? fm.attributesOfItem(atPath: path),
               let bytes = attrs[.size] as? Int64 { size = bytes }
            _ = queue.add(RemovalItem(path: path, onDisk: size))
        }
        print("")
        print("4. queued \(queue.count) items, \(ByteFormat.string(queue.reclaimableBytes)) reclaimable")

        // 5. Move to the Trash.
        //
        // fileManagerOnly: NSWorkspace.recycle needs a running main run loop, and
        // a command-line tool has none — its completion handler would never fire.
        let trasher = Trasher(strategy: .fileManagerOnly)
        // Snapshot the queue's paths first: the closure below crosses a task
        // boundary and must not capture the mutable queue itself.
        let queuedPaths = queue.paths
        let transaction = runBlocking { await trasher.trash(queuedPaths) }

        print("")
        print("5. moved \(transaction.moved.count) items to the Trash")
        for item in transaction.moved {
            print("     \(shorten(item.originalPath))")
            print("       → \(shorten(item.trashedPath))")
        }
        for failure in transaction.failed {
            print("     FAILED \(shorten(failure.path)): \(failure.message)")
        }

        let goneFromOriginal = paths.allSatisfy { !fm.fileExists(atPath: $0) }
        let presentInTrash = transaction.moved.allSatisfy { fm.fileExists(atPath: $0.trashedPath) }
        print("")
        print("   originals gone:      \(goneFromOriginal ? "yes" : "NO")")
        print("   present in Trash:    \(presentInTrash ? "yes" : "NO")")

        // 6. Undo, and prove the bytes came back unchanged.
        let failures = runBlocking { await trasher.undo(transaction) }
        print("")
        print("6. undo: \(transaction.moved.count - failures.count) restored, \(failures.count) failed")

        var restoredCorrectly = true
        for (relative, bytes) in files {
            let path = root.appending(path: relative).path(percentEncoded: false)
            guard let attrs = try? fm.attributesOfItem(atPath: path),
                  let size = attrs[.size] as? Int, size == bytes else {
                print("     NOT RESTORED: \(relative)")
                restoredCorrectly = false
                continue
            }
            print("     restored \(relative) at its original path, \(size) bytes")
        }

        // 7. Clean up after ourselves — to the Trash, never permanently.
        let cleanup = runBlocking { await trasher.trash([root.path(percentEncoded: false)]) }
        print("")
        print("7. cleaned up: test folder moved to the Trash")
        if let moved = cleanup.moved.first {
            print("     \(shorten(moved.trashedPath))")
        }

        let passed = goneFromOriginal && presentInTrash && restoredCorrectly
            && transaction.failed.isEmpty && failures.isEmpty
        print("")
        print(passed
              ? "PASS — delete and undo both work on real files on this volume."
              : "FAIL — see the lines above.")
        return passed ? 0 : 1
    }

    /// Runs an async call to completion from synchronous code.
    ///
    /// A command-line tool has no run loop to await on, so the semaphore is the
    /// bridge. Safe here because nothing in the deletion path needs the main
    /// queue under the `.fileManagerOnly` strategy.
    private static func runBlocking<T: Sendable>(_ work: @escaping @Sendable () async -> T) -> T {
        let semaphore = DispatchSemaphore(value: 0)
        let box = ResultBox<T>()
        Task {
            box.value = await work()
            semaphore.signal()
        }
        semaphore.wait()
        return box.value!
    }

    private final class ResultBox<T: Sendable>: @unchecked Sendable {
        var value: T?
    }

    private static func shorten(_ path: String) -> String {
        let home = NSHomeDirectory()
        return path.hasPrefix(home) ? "~" + path.dropFirst(home.count) : path
    }
}

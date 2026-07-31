import CryptoKit
import Darwin
import Foundation

/// A set of files with identical contents.
public struct DuplicateGroup: Sendable, Identifiable {
    public var id: String { paths.first ?? "" }
    public let paths: [String]
    /// Logical size of one copy — what the files contain.
    public let bytes: Int64
    /// Size on disk of one copy — what deleting one actually returns. Larger than
    /// `bytes` for small files (block quantization), smaller for compressed ones.
    public let bytesOnDisk: Int64

    /// What deleting all but one copy would free.
    public var reclaimableBytes: Int64 { Int64(paths.count - 1) * bytesOnDisk }
}

public struct DuplicateProgress: Sendable {
    public var stage: String
    public var hashed: Int
    public var candidates: Int
}

/// Finds byte-identical files in a finished scan.
///
/// Three stages, because hashing every file on a 1.4M-file disk would take longer
/// than the scan itself:
///
/// 1. group by exact size — free, the scan already knows every size;
/// 2. hash the first and last 64 KiB of each candidate — two reads, and it
///    separates files that merely happen to share a size;
/// 3. hash the whole file, only for what survives stage 2.
///
/// Stage 2 is what makes this practical: files of equal size are common, files
/// with equal *edges* almost never differ.
public struct Duplicates: Sendable {
    /// Below this, duplicates are not worth a user's attention and hashing them
    /// dominates the run.
    public var minimumBytes: Int64 = 4 * 1024
    /// Bytes read from each end in stage 2.
    static let edgeBytes = 64 * 1024

    public init(minimumBytes: Int64 = 4 * 1024) {
        self.minimumBytes = minimumBytes
    }

    /// Blocking, parallel across files. Keep it off the main thread.
    public func find(
        in result: ScanResult,
        isCancelled: @escaping @Sendable () -> Bool = { false },
        onProgress: (@Sendable (DuplicateProgress) -> Void)? = nil
    ) -> [DuplicateGroup] {
        let arena = result.arena

        // Stage 1 — group by size, free.
        //
        // Keyed on LOGICAL size, not size on disk. Duplication is a property of
        // content, and allocated size is quantized to the block size: every file
        // from 1 byte to 4 KiB reports the same 4 KiB, so an allocated-size key
        // both merges unrelated files into one group and lets tiny files slip past
        // a byte-denominated threshold.
        var bySize: [Int64: [Int32]] = [:]
        for node in 1..<Int32(arena.count) where !arena.isDirectory(node) {
            let logical = arena.logical(node)
            guard logical >= minimumBytes else { continue }
            // A hard link is the same inode, not a copy; the scan records the extra
            // names with zero size, so this also skips them.
            guard arena.onDisk(node) > 0 else { continue }
            // Never read a dataless file: opening one downloads it from iCloud.
            guard arena.fileFlags(node) & Self.datalessFlag == 0 else { continue }
            bySize[logical, default: []].append(node)
        }
        let sizeGroups = bySize.filter { $0.value.count > 1 }
        guard !sizeGroups.isEmpty else { return [] }

        let candidates = sizeGroups.values.reduce(0) { $0 + $1.count }
        onProgress?(DuplicateProgress(stage: "Comparing candidates", hashed: 0,
                                      candidates: candidates))

        // Stage 2 then 3, per size group. Groups are independent, so they run
        // concurrently on a dispatch queue — never the cooperative pool, since
        // every read here blocks.
        let paths = sizeGroups.mapValues { nodes in
            nodes.map { arena.path($0, root: result.rootPath) }
        }
        // Size on disk of one copy, so the reclaim figure is what freeing actually
        // returns rather than what the file logically contains.
        let onDiskPerCopy = sizeGroups.mapValues { nodes in
            nodes.map { arena.onDisk($0) }.min() ?? 0
        }
        let collector = GroupCollector()
        let sizes = Array(paths.keys)

        DispatchQueue.concurrentPerform(iterations: sizes.count) { index in
            if isCancelled() { return }
            let size = sizes[index]
            guard let group = paths[size] else { return }

            // Stage 2: edge hash.
            var byEdge: [String: [String]] = [:]
            for path in group {
                guard let digest = Self.edgeDigest(path: path, size: size) else { continue }
                byEdge[digest, default: []].append(path)
            }

            // Stage 3: full hash, only for survivors.
            for (_, survivors) in byEdge where survivors.count > 1 {
                var byFull: [String: [String]] = [:]
                for path in survivors {
                    guard let digest = Self.fullDigest(path: path) else { continue }
                    byFull[digest, default: []].append(path)
                }
                for (_, identical) in byFull where identical.count > 1 {
                    collector.add(DuplicateGroup(
                        paths: identical.sorted(), bytes: size,
                        bytesOnDisk: onDiskPerCopy[size] ?? size))
                }
            }
            collector.note(hashed: group.count)
            onProgress?(DuplicateProgress(stage: "Comparing candidates",
                                          hashed: collector.hashedCount,
                                          candidates: candidates))
        }

        return collector.groups.sorted { $0.reclaimableBytes > $1.reclaimableBytes }
    }

    /// SF_DATALESS (sys/stat.h:359) — content lives in the cloud, not on disk.
    static let datalessFlag: UInt32 = 0x4000_0000

    /// SHA-256 of the first and last 64 KiB, plus the size.
    ///
    /// Including the tail matters: media files and archives often share long
    /// identical headers, so a head-only probe would send far too much to stage 3.
    static func edgeDigest(path: String, size: Int64) -> String? {
        let fd = path.withCString { open($0, O_RDONLY) }
        guard fd >= 0 else { return nil }
        defer { close(fd) }

        var hasher = SHA256()
        withUnsafeBytes(of: size.littleEndian) { hasher.update(bufferPointer: $0) }

        var buffer = [UInt8](repeating: 0, count: edgeBytes)
        let head = read(fd, &buffer, edgeBytes)
        guard head > 0 else { return nil }
        buffer.withUnsafeBytes { hasher.update(bufferPointer: .init(rebasing: $0[0..<head])) }

        if size > Int64(edgeBytes) {
            let offset = max(0, size - Int64(edgeBytes))
            guard lseek(fd, off_t(offset), SEEK_SET) >= 0 else { return nil }
            let tail = read(fd, &buffer, edgeBytes)
            if tail > 0 {
                buffer.withUnsafeBytes {
                    hasher.update(bufferPointer: .init(rebasing: $0[0..<tail]))
                }
            }
        }
        return hasher.finalize().compactMap { String(format: "%02x", $0) }.joined()
    }

    /// SHA-256 of the whole file, streamed so a 4 GB video does not become 4 GB
    /// of resident memory.
    static func fullDigest(path: String) -> String? {
        let fd = path.withCString { open($0, O_RDONLY) }
        guard fd >= 0 else { return nil }
        defer { close(fd) }

        var hasher = SHA256()
        let chunk = 1 << 20
        var buffer = [UInt8](repeating: 0, count: chunk)
        while true {
            let n = read(fd, &buffer, chunk)
            if n < 0 { return nil }
            if n == 0 { break }
            buffer.withUnsafeBytes { hasher.update(bufferPointer: .init(rebasing: $0[0..<n])) }
        }
        return hasher.finalize().compactMap { String(format: "%02x", $0) }.joined()
    }
}

/// Collects groups from the concurrent workers.
private final class GroupCollector: @unchecked Sendable {
    private let lock = NSLock()
    private var storage: [DuplicateGroup] = []
    private var hashed = 0

    var groups: [DuplicateGroup] {
        lock.lock(); defer { lock.unlock() }; return storage
    }
    var hashedCount: Int {
        lock.lock(); defer { lock.unlock() }; return hashed
    }
    func add(_ group: DuplicateGroup) {
        lock.lock(); storage.append(group); lock.unlock()
    }
    func note(hashed count: Int) {
        lock.lock(); hashed += count; lock.unlock()
    }
}

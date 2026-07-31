import Foundation

/// Coarse grouping by what a file *is*, from its extension.
///
/// Extension-based on purpose: reading UTIs would mean touching every file, and
/// touching a dataless iCloud file downloads it. A wrong bucket costs a
/// mislabeled row; a download costs gigabytes.
public enum FileKind: String, Sendable, CaseIterable, Identifiable {
    case video, image, audio, archive, document, code, diskImage, other

    public var id: String { rawValue }

    public var title: String {
        switch self {
        case .video: "Video"
        case .image: "Images"
        case .audio: "Audio"
        case .archive: "Archives"
        case .document: "Documents"
        case .code: "Code"
        case .diskImage: "Disk images & installers"
        case .other: "Other"
        }
    }

    public var symbol: String {
        switch self {
        case .video: "film"
        case .image: "photo"
        case .audio: "waveform"
        case .archive: "doc.zipper"
        case .document: "doc.text"
        case .code: "chevron.left.forwardslash.chevron.right"
        case .diskImage: "opticaldiscdrive"
        case .other: "doc"
        }
    }

    static let byExtension: [String: FileKind] = {
        var map: [String: FileKind] = [:]
        func add(_ kind: FileKind, _ exts: [String]) { for e in exts { map[e] = kind } }
        add(.video, ["mp4", "mov", "mkv", "avi", "m4v", "webm", "wmv", "flv", "mpg", "mpeg"])
        add(.image, ["jpg", "jpeg", "png", "gif", "heic", "heif", "tiff", "tif", "bmp",
                     "webp", "raw", "cr2", "nef", "arw", "psd", "svg"])
        add(.audio, ["mp3", "m4a", "wav", "aac", "flac", "aiff", "ogg", "opus", "wma"])
        add(.archive, ["zip", "tar", "gz", "bz2", "xz", "7z", "rar", "tgz", "zst", "xip"])
        add(.document, ["pdf", "doc", "docx", "xls", "xlsx", "ppt", "pptx", "pages",
                        "numbers", "key", "txt", "rtf", "md", "epub", "csv"])
        add(.code, ["swift", "c", "h", "cpp", "m", "mm", "java", "kt", "py", "js", "ts",
                    "tsx", "jsx", "go", "rs", "rb", "php", "html", "css", "json", "xml",
                    "yaml", "yml", "sh", "sql", "o", "a", "dylib"])
        add(.diskImage, ["dmg", "iso", "pkg", "img", "vmdk", "qcow2", "vdi", "sparsebundle",
                         "sparseimage", "raw"])
        return map
    }()

    public init(path: String) {
        let ext = (path as NSString).pathExtension.lowercased()
        self = FileKind.byExtension[ext] ?? .other
    }
}

/// One row in a smart list.
public struct SmartListEntry: Sendable, Identifiable, Hashable {
    public var id: Int32 { node }
    public let node: Int32
    public let path: String
    public let name: String
    public let onDisk: Int64
    public let accessed: Date?
    public let isDirectory: Bool
}

/// Totals for one kind.
public struct KindSummary: Sendable, Identifiable {
    public var id: String { kind.rawValue }
    public let kind: FileKind
    public let bytes: Int64
    public let count: Int
}

/// Derived views over a finished scan. Pure computation — no filesystem access,
/// so these are instant even on a 1.6M-node tree.
public struct SmartLists: Sendable {
    let result: ScanResult

    public init(_ result: ScanResult) { self.result = result }

    /// Largest individual files, biggest first.
    public func biggestFiles(limit: Int = 100) -> [SmartListEntry] {
        top(limit: limit) { !result.arena.isDirectory($0) }
    }

    /// Largest folders by total subtree size.
    ///
    /// The scan root itself is excluded — "your home folder is the biggest folder"
    /// is not an insight.
    public func biggestFolders(limit: Int = 100) -> [SmartListEntry] {
        top(limit: limit) { $0 != 0 && result.arena.isDirectory($0) }
    }

    /// Files not read in `days`, largest first.
    ///
    /// Access time is a *hint*, not a fact: Spotlight indexing, backups and
    /// antivirus scans all touch atime without a human opening anything. Callers
    /// must present this as "probably unused", never as certainty.
    public func notAccessedIn(days: Int, limit: Int = 100) -> [SmartListEntry] {
        let cutoff = Int32(Date().addingTimeInterval(-Double(days) * 86_400).timeIntervalSince1970)
        return top(limit: limit) { node in
            guard !result.arena.isDirectory(node) else { return false }
            let atime = result.arena.accessTime(node)
            // atime 0 means the filesystem did not report one; excluded rather
            // than treated as "last touched in 1970".
            return atime > 0 && atime < cutoff
        }
    }

    /// Bytes and counts per kind, biggest first.
    public func byKind() -> [KindSummary] {
        var bytes = [FileKind: Int64]()
        var counts = [FileKind: Int]()
        let arena = result.arena

        for node in 1..<Int32(arena.count) where !arena.isDirectory(node) {
            let size = arena.onDisk(node)
            guard size > 0 else { continue }
            let kind = FileKind(path: arena.name(node))
            bytes[kind, default: 0] += size
            counts[kind, default: 0] += 1
        }

        return bytes.map { KindSummary(kind: $0.key, bytes: $0.value, count: counts[$0.key] ?? 0) }
            .sorted { $0.bytes > $1.bytes }
    }

    /// Every file of one kind, largest first.
    public func files(ofKind kind: FileKind, limit: Int = 200) -> [SmartListEntry] {
        top(limit: limit) { node in
            !result.arena.isDirectory(node) && FileKind(path: result.arena.name(node)) == kind
        }
    }

    /// Top-N by size without sorting the whole tree.
    ///
    /// A full sort of 1.6M nodes to show 100 rows would cost more than the scan
    /// did; this keeps a bounded candidate list and sorts only that.
    private func top(limit: Int, where include: (Int32) -> Bool) -> [SmartListEntry] {
        let arena = result.arena
        var best: [(node: Int32, size: Int64)] = []
        best.reserveCapacity(limit * 2)
        var threshold: Int64 = 0

        for node in 1..<Int32(arena.count) {
            let size = arena.onDisk(node)
            guard size > threshold, include(node) else { continue }
            best.append((node, size))
            if best.count >= limit * 2 {
                best.sort { $0.size > $1.size }
                best.removeLast(best.count - limit)
                threshold = best.last?.size ?? 0
            }
        }
        best.sort { $0.size > $1.size }

        return best.prefix(limit).map { candidate in
            SmartListEntry(
                node: candidate.node,
                path: arena.path(candidate.node, root: result.rootPath),
                name: arena.name(candidate.node),
                onDisk: candidate.size,
                accessed: arena.accessTime(candidate.node) > 0
                    ? Date(timeIntervalSince1970: Double(arena.accessTime(candidate.node)))
                    : nil,
                isDirectory: arena.isDirectory(candidate.node))
        }
    }
}

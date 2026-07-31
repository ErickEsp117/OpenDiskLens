import Darwin
import Foundation
import UniformTypeIdentifiers

/// Everything worth knowing about one file, read fresh from disk.
///
/// The scan already knows most of this, but a scan is a snapshot: by the time
/// someone opens an inspector the file may have changed, and an inspector that
/// shows stale numbers is worse than one that costs a `stat`. One file is cheap.
public struct FileDetails: Sendable {
    public let path: String
    public let name: String
    public let isDirectory: Bool
    public let isSymlink: Bool
    public let symlinkTarget: String?

    /// Bytes the file contains.
    public let logical: Int64
    /// Bytes it occupies. `st_blocks` is always 512-byte units, whatever the
    /// volume's block size.
    public let onDisk: Int64

    public let created: Date?
    public let modified: Date?
    public let accessed: Date?

    /// Names pointing at this same inode.
    public let linkCount: Int
    public let inode: UInt64
    public let owner: String?
    public let group: String?
    /// `rwxr-xr-x`, as `ls -l` shows it.
    public let permissions: String

    /// Content lives in iCloud, not on this Mac (`SF_DATALESS`).
    public let isDataless: Bool
    /// Transparently compressed by the filesystem (`UF_COMPRESSED`).
    public let isCompressed: Bool
    /// SIP-protected (`SF_RESTRICTED`); writing needs an entitlement.
    public let isSIPProtected: Bool
    public let isImmutable: Bool

    /// A human description of the type, from the extension.
    public let kind: String

    /// Why `onDisk` and `logical` differ, when they do.
    ///
    /// This is the whole reason the inspector exists: "12 KB" next to "4 KB" looks
    /// like a bug until someone explains block rounding, and a 954 GB sparse file
    /// that occupies 3 GB looks like a bug in the other direction.
    public var sizeExplanation: String? {
        if isDataless {
            return "The contents are in iCloud, not on this Mac, so it occupies nothing here. "
                + "Opening it would download \(ByteFormat.string(logical))."
        }
        if isDirectory { return nil }
        if isCompressed, onDisk < logical {
            return "Stored compressed by the filesystem: it contains "
                + "\(ByteFormat.string(logical)) but occupies \(ByteFormat.string(onDisk))."
        }
        if logical > onDisk * 2, onDisk > 0 {
            return "Sparse file: it reports \(ByteFormat.string(logical)), but only "
                + "\(ByteFormat.string(onDisk)) has actually been written. Disk-image and "
                + "virtual-machine files behave this way."
        }
        if onDisk > logical {
            return "Files are stored in whole blocks, so \(ByteFormat.string(logical)) "
                + "occupies \(ByteFormat.string(onDisk)) on disk."
        }
        return nil
    }

    /// What deleting this would actually free.
    public var reclaimNote: String? {
        if isDataless { return "Removing it frees nothing locally — it is not stored here." }
        if linkCount > 1 {
            return "\(linkCount) names point at this same data. Deleting this one frees "
                + "nothing until the last name is gone."
        }
        return nil
    }

    /// Reads one path. Nil when it no longer exists.
    ///
    /// `lstat`, not `stat`: a symlink must describe itself, not whatever it points
    /// at — that is also the thing the deletion path would move.
    public static func read(path: String) -> FileDetails? {
        var st = stat()
        guard lstat(path, &st) == 0 else { return nil }

        let mode = st.st_mode & S_IFMT
        let isDirectory = mode == S_IFDIR
        let isSymlink = mode == S_IFLNK

        var target: String?
        if isSymlink {
            var buffer = [CChar](repeating: 0, count: Int(PATH_MAX))
            let n = readlink(path, &buffer, buffer.count - 1)
            if n > 0 { buffer[n] = 0; target = String(cString: buffer) }
        }

        // Flag values transcribed from sys/stat.h on macOS 26.1.
        let ufCompressed: UInt32 = 0x0000_0020
        let ufImmutable: UInt32 = 0x0000_0002
        let sfImmutable: UInt32 = 0x0002_0000
        let sfRestricted: UInt32 = 0x0008_0000
        let sfDataless: UInt32 = 0x4000_0000
        let flags = st.st_flags

        let ext = (path as NSString).pathExtension
        let kind: String = {
            if isDirectory { return path.hasSuffix(".app") ? "Application" : "Folder" }
            if isSymlink { return "Alias" }
            if let type = UTType(filenameExtension: ext), let description = type.localizedDescription {
                return description.capitalized
            }
            return ext.isEmpty ? "Document" : "\(ext.uppercased()) file"
        }()

        return FileDetails(
            path: path,
            name: (path as NSString).lastPathComponent,
            isDirectory: isDirectory,
            isSymlink: isSymlink,
            symlinkTarget: target,
            logical: Int64(st.st_size),
            onDisk: Int64(st.st_blocks) * 512,
            created: date(st.st_birthtimespec),
            modified: date(st.st_mtimespec),
            accessed: date(st.st_atimespec),
            linkCount: Int(st.st_nlink),
            inode: UInt64(st.st_ino),
            owner: userName(st.st_uid),
            group: groupName(st.st_gid),
            permissions: permissionString(st.st_mode),
            isDataless: flags & sfDataless != 0,
            isCompressed: flags & ufCompressed != 0,
            isSIPProtected: flags & sfRestricted != 0,
            isImmutable: flags & (ufImmutable | sfImmutable) != 0,
            kind: kind)
    }

    private static func date(_ ts: timespec) -> Date? {
        ts.tv_sec > 0 ? Date(timeIntervalSince1970: Double(ts.tv_sec)) : nil
    }

    private static func userName(_ uid: uid_t) -> String? {
        guard let pw = getpwuid(uid) else { return nil }
        return String(cString: pw.pointee.pw_name)
    }

    private static func groupName(_ gid: gid_t) -> String? {
        guard let gr = getgrgid(gid) else { return nil }
        return String(cString: gr.pointee.gr_name)
    }

    /// `rwxr-xr-x`, matching `ls -l`.
    private static func permissionString(_ mode: mode_t) -> String {
        let bits: [(mode_t, String)] = [
            (0o400, "r"), (0o200, "w"), (0o100, "x"),
            (0o040, "r"), (0o020, "w"), (0o010, "x"),
            (0o004, "r"), (0o002, "w"), (0o001, "x"),
        ]
        return bits.map { mode & $0.0 != 0 ? $0.1 : "-" }.joined()
    }
}

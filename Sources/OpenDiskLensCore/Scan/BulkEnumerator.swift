import Darwin
import Foundation

/// Reads a directory's entries with their attributes using `getattrlistbulk(2)`.
///
/// The prototype lives in `<sys/unistd.h>`; the constants in `<sys/attr.h>`.
/// One syscall returns dozens of entries *with* their metadata, versus the two
/// or three syscalls per file that `readdir` + `lstat` costs. On a home
/// directory with hundreds of thousands of files that difference dominates the
/// entire scan.
struct BulkEnumerator {
    /// 64 KiB holds a few hundred entries; big enough that syscall overhead
    /// stops mattering, small enough to stay in cache.
    private static let bufferSize = 64 * 1024

    /// Attributes we ask for on every entry.
    ///
    /// `ATTR_CMN_RETURNED_ATTRS | ATTR_CMN_NAME` is `ATTR_BULK_REQUIRED` — the
    /// call fails without it.
    private static var attrList: attrlist {
        var a = attrlist()
        a.bitmapcount = Attr.bitMapCount
        a.commonattr = Attr.cmnReturnedAttrs | Attr.cmnName | Attr.cmnDevID
            | Attr.cmnObjType | Attr.cmnModTime | Attr.cmnAccTime
            | Attr.cmnFlags | Attr.cmnFileID | Attr.cmnError
        a.fileattr = Attr.fileLinkCount | Attr.fileTotalSize | Attr.fileAllocSize
        return a
    }

    /// `FSOPT_NOFOLLOW` so a symlink is never silently traversed, and
    /// `FSOPT_PACK_INVAL_ATTRS` so unsupported attributes are zero-filled at a
    /// stable position instead of shifting every field after them.
    private static let options = UInt64(Attr.optNoFollow | Attr.optPackInvalAttrs)

    /// Opens `path` as a directory. Caller owns the descriptor.
    ///
    /// `O_NOFOLLOW` matters: without it, a symlink pointing at `/` turns a scan
    /// of one folder into a scan of the whole machine.
    static func openDirectory(path: String) -> Int32 {
        path.withCString { cs in
            Darwin.open(cs, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
        }
    }

    /// Opens a child directory relative to an already-open parent descriptor.
    ///
    /// `openat` avoids rebuilding (and re-resolving) a full path for every
    /// directory, which is both faster and immune to PATH_MAX.
    static func openChildDirectory(parent: Int32, name: String) -> Int32 {
        name.withCString { cs in
            Darwin.openat(parent, cs, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
        }
    }

    /// Calls `body` for every entry in the open directory `fd`.
    ///
    /// Returns the `errno` that ended enumeration, or 0 on clean completion.
    static func enumerate(fd: Int32, _ body: (inout RawEntry) -> Void) -> Int32 {
        var list = attrList
        let buffer = UnsafeMutableRawPointer.allocate(
            byteCount: bufferSize, alignment: MemoryLayout<UInt64>.alignment
        )
        defer { buffer.deallocate() }

        while true {
            let count = getattrlistbulk(fd, &list, buffer, bufferSize, options)
            if count < 0 { return errno }
            if count == 0 { return 0 }  // end of directory

            var cursor = AttrBufferCursor(base: UnsafeRawPointer(buffer), byteCount: bufferSize)
            var decoded = 0
            while decoded < Int(count), var entry = cursor.next() {
                decoded += 1
                // Defensive: the kernel does not return "." or ".." here, but a
                // future filesystem could, and recursing into ".." is fatal.
                if entry.name == "." || entry.name == ".." { continue }
                if entry.error != 0 { continue }
                body(&entry)
            }
        }
    }
}

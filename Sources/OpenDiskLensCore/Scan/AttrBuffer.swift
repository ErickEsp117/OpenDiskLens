import Darwin
import Foundation

/// One directory entry decoded from a `getattrlistbulk` result buffer.
struct RawEntry {
    var name: String
    var objType: ObjType
    var fileID: UInt64
    var devID: Int32
    var linkCount: UInt32
    var logicalSize: Int64
    var allocSize: Int64
    var flags: UInt32
    var modTime: Int32
    var accTime: Int32
    var error: Int32
}

/// Cursor over a `getattrlistbulk` buffer.
///
/// Entries are decoded by consulting each entry's own `ATTR_CMN_RETURNED_ATTRS`
/// bitmap — never by assuming fixed offsets. A filesystem is free to omit
/// attributes it cannot supply, and reading a field the kernel did not return
/// silently yields garbage sizes. Fields are packed with no alignment padding,
/// so every multi-byte read goes through `loadUnaligned`.
struct AttrBufferCursor {
    private let base: UnsafeRawPointer
    private let end: Int
    private var offset: Int

    init(base: UnsafeRawPointer, byteCount: Int) {
        self.base = base
        self.end = byteCount
        self.offset = 0
    }

    /// Decodes the next entry, or returns nil when the buffer is exhausted.
    mutating func next() -> RawEntry? {
        guard offset + 4 <= end else { return nil }

        let entryStart = offset
        let entryLength = Int(base.load(fromByteOffset: entryStart, as: UInt32.self))
        guard entryLength >= 4, entryStart + entryLength <= end else { return nil }
        // Always advance by the kernel-reported length, whatever we manage to parse.
        defer { offset = entryStart + entryLength }

        var p = entryStart + 4

        // ATTR_CMN_RETURNED_ATTRS is mandatory (ATTR_BULK_REQUIRED) and always
        // comes first, regardless of bit order.
        let returned = base.loadUnaligned(fromByteOffset: p, as: attribute_set_t.self)
        p += MemoryLayout<attribute_set_t>.size

        var e = RawEntry(
            name: "", objType: .unknown, fileID: 0, devID: 0, linkCount: 1,
            logicalSize: 0, allocSize: 0, flags: 0, modTime: 0, accTime: 0, error: 0
        )

        let common = returned.commonattr
        let file = returned.fileattr

        // ATTR_CMN_ERROR breaks bit order: it sits immediately after
        // ATTR_CMN_RETURNED_ATTRS, *before* ATTR_CMN_NAME, despite its bit
        // (0x20000000) placing it near the end. attr.h documents the position of
        // RETURNED_ATTRS but not this one.
        //
        // Verified by hexdump of a real buffer from ~/Downloads on macOS 26.1:
        //   0000  a0 00 00 00                      entry length = 160
        //   0004  0b 14 04 a2 ...                  returned attribute_set_t (20 B)
        //   0024  00 00 00 00                      <- ATTR_CMN_ERROR
        //   0028  50 00 00 00  2f 00 00 00         <- ATTR_CMN_NAME attrreference
        //                                             (dataoffset 80, length 47)
        //   0036  17 00 00 01                      DEVID = 16777239
        //   0040  01 00 00 00                      OBJTYPE = VREG
        //   0108  "WhatsApp Image ....jpeg\0"      name at 28 + 80
        // Reading NAME at offset 24 instead shifts every later field by four
        // bytes, which yields binary garbage for names, a bogus object type
        // (so no directory is ever descended into) and plausible-but-wrong sizes.
        if common & Attr.cmnError != 0 {
            e.error = Int32(bitPattern: base.loadUnaligned(fromByteOffset: p, as: UInt32.self))
            p += 4
        }

        // Remaining common attributes, in ascending bit order.
        if common & Attr.cmnName != 0 {
            let ref = base.loadUnaligned(fromByteOffset: p, as: attrreference_t.self)
            // attr_dataoffset is relative to the attrreference itself.
            let nameStart = p + Int(ref.attr_dataoffset)
            let len = Int(ref.attr_length)
            if len > 0, nameStart >= 0, nameStart + len <= end {
                let bytes = UnsafeRawBufferPointer(start: base + nameStart, count: len)
                // attr_length includes the NUL terminator.
                let cChars = bytes.prefix(max(0, len - 1))
                e.name = String(decoding: cChars, as: UTF8.self)
            }
            p += MemoryLayout<attrreference_t>.size
        }
        if common & Attr.cmnDevID != 0 {
            e.devID = base.loadUnaligned(fromByteOffset: p, as: Int32.self)
            p += 4
        }
        if common & Attr.cmnObjType != 0 {
            e.objType = ObjType(raw: base.loadUnaligned(fromByteOffset: p, as: UInt32.self))
            p += 4
        }
        if common & Attr.cmnModTime != 0 {
            let ts = base.loadUnaligned(fromByteOffset: p, as: timespec.self)
            e.modTime = Int32(truncatingIfNeeded: ts.tv_sec)
            p += MemoryLayout<timespec>.size
        }
        if common & Attr.cmnAccTime != 0 {
            let ts = base.loadUnaligned(fromByteOffset: p, as: timespec.self)
            e.accTime = Int32(truncatingIfNeeded: ts.tv_sec)
            p += MemoryLayout<timespec>.size
        }
        if common & Attr.cmnFlags != 0 {
            e.flags = base.loadUnaligned(fromByteOffset: p, as: UInt32.self)
            p += 4
        }
        if common & Attr.cmnFileID != 0 {
            e.fileID = base.loadUnaligned(fromByteOffset: p, as: UInt64.self)
            p += 8
        }

        // File attributes, in ascending bit order. Directories return none of
        // these; their sizes come from aggregating children.
        if file & Attr.fileLinkCount != 0 {
            e.linkCount = base.loadUnaligned(fromByteOffset: p, as: UInt32.self)
            p += 4
        }
        if file & Attr.fileTotalSize != 0 {
            e.logicalSize = base.loadUnaligned(fromByteOffset: p, as: Int64.self)
            p += 8
        }
        if file & Attr.fileAllocSize != 0 {
            e.allocSize = base.loadUnaligned(fromByteOffset: p, as: Int64.self)
            p += 8
        }

        return e
    }
}

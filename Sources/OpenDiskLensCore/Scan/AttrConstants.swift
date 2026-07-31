import Darwin

/// `attrlist` constants, transcribed from
/// `/Library/Developer/CommandLineTools/SDKs/MacOSX.sdk/usr/include/sys/attr.h`
/// on macOS 26.1 and pinned here so a wrong value can never be silently
/// introduced from memory. Line numbers refer to that header.
///
/// Two of these are commonly misremembered — both were wrong in our own early
/// notes — so they carry the header line explicitly.
enum Attr {
    static let bitMapCount: UInt16 = 5              // ATTR_BIT_MAP_COUNT, attr.h:89

    // MARK: - Common attributes
    static let cmnName: UInt32          = 0x0000_0001   // attr.h:407, attrreference_t
    static let cmnDevID: UInt32         = 0x0000_0002   // attr.h:408, dev_t (Int32)
    static let cmnObjType: UInt32       = 0x0000_0008   // attr.h:410, fsobj_type_t (UInt32)
    static let cmnModTime: UInt32       = 0x0000_0400   // attr.h:417, timespec
    static let cmnAccTime: UInt32       = 0x0000_1000   // attr.h:419, timespec
    static let cmnFlags: UInt32         = 0x0004_0000   // attr.h:425 — NOT 0x00400000
    static let cmnFileID: UInt32        = 0x0200_0000   // attr.h:443, UInt64
    static let cmnError: UInt32         = 0x2000_0000   // attr.h:447 — NOT 0x40000000
    static let cmnReturnedAttrs: UInt32 = 0x8000_0000   // attr.h:454, always first in buffer

    // MARK: - File attributes
    static let fileLinkCount: UInt32 = 0x0000_0001  // attr.h:537, UInt32
    static let fileTotalSize: UInt32 = 0x0000_0002  // attr.h:538, off_t — logical
    static let fileAllocSize: UInt32 = 0x0000_0004  // attr.h:539, off_t — on disk

    // MARK: - Extended common attributes (require FSOPT_ATTR_CMN_EXTENDED)
    static let cmnExtPrivateSize: UInt32    = 0x0000_0008  // attr.h:558 — bytes NOT shared
    static let cmnExtNoFirmLinkPath: UInt32 = 0x0000_0020  // attr.h:560
    static let cmnExtRealDevID: UInt32      = 0x0000_0040  // attr.h:561
    static let cmnExtCloneID: UInt32        = 0x0000_0100  // attr.h:563
    static let cmnExtCloneRefCnt: UInt32    = 0x0000_1000  // attr.h:567

    // MARK: - Options
    static let optNoFollow: UInt32       = 0x0000_0001  // FSOPT_NOFOLLOW, attr.h:46
    static let optPackInvalAttrs: UInt32 = 0x0000_0008  // FSOPT_PACK_INVAL_ATTRS, attr.h:50
    static let optCmnExtended: UInt32    = 0x0000_0020  // FSOPT_ATTR_CMN_EXTENDED, attr.h:53
}

/// `fsobj_type_t` values we care about (`sys/vnode.h`).
enum ObjType: UInt8 {
    case unknown = 0
    case regular = 1   // VREG
    case directory = 2 // VDIR
    case symlink = 3   // VLNK
    case other = 4

    init(raw: UInt32) {
        switch raw {
        case 1: self = .regular      // VREG
        case 2: self = .directory    // VDIR
        case 5: self = .symlink      // VLNK
        case 0: self = .unknown
        default: self = .other
        }
    }
}

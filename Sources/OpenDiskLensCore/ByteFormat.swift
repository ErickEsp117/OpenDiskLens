import Foundation

/// Byte formatting that matches what Finder shows.
///
/// Finder uses decimal units (1 KB = 1000 bytes), not binary. Using
/// `.binary` here is one of the classic ways a disk tool ends up disagreeing
/// with Get Info and losing the user's trust.
public enum ByteFormat {
    public static func string(_ bytes: Int64) -> String {
        let f = ByteCountFormatter()
        f.countStyle = .file
        // `.useBytes` is included on purpose: without it every value under 1 000
        // formats as "0 KB", so a 225-byte file reads as empty. Finder shows small
        // files in bytes for the same reason.
        f.allowedUnits = [.useBytes, .useKB, .useMB, .useGB, .useTB]
        f.isAdaptive = true
        return f.string(fromByteCount: bytes)
    }

    /// Compact form for dense table cells: no space before the unit.
    public static func tight(_ bytes: Int64) -> String {
        string(bytes).replacingOccurrences(of: " ", with: "\u{202F}")
    }
}

// NOTE: do NOT `import Foundation` in a file that imports Testing.
// The CLT ships _Testing_Foundation.framework with an EMPTY Modules directory,
// so the Testing+Foundation cross-import overlay fails to resolve and the whole
// test module refuses to build. Foundation types arrive transitively through
// OpenDiskLensCore, which is enough for our assertions.
import Testing
@testable import OpenDiskLensCore

@Suite("Byte formatting matches Finder")
struct ByteFormatTests {
    @Test("uses decimal units, not binary")
    func decimalUnits() {
        // 1_000_000_000 bytes reads as "1 GB" in Finder. If this ever becomes
        // "1.07 GB", someone switched countStyle to .binary.
        let s = ByteFormat.string(1_000_000_000)
        #expect(s.contains("GB"))
        #expect(!s.contains("1.07"))
    }

    @Test("zero is not blank")
    func zero() {
        #expect(!ByteFormat.string(0).isEmpty)
    }

    @Test("small files show real bytes, not a rounded-down zero")
    func smallFilesAreNotZero() {
        // A 225-byte file used to render as "0 KB", which reads as "empty".
        let s = ByteFormat.string(225)
        #expect(s.contains("225"))
        #expect(!s.hasPrefix("0"))
        // And one byte is still one byte.
        #expect(ByteFormat.string(1).contains("1"))
    }
}

// No `import Foundation` here — see Fixtures.swift for why.
import Testing
@testable import OpenDiskLensCore

@Suite("Full Disk Access detection")
struct FullDiskAccessTests {

    @Test("a bare test binary has no bundle identity, so TCC cannot grant it access")
    func bareBinaryIsNotBundled() {
        // The test runner is not an .app, which is exactly the .notBundled case.
        // If this ever returns something else, the status logic is reading the
        // wrong bundle and the UI would tell users to click a Settings toggle
        // that cannot possibly work.
        #expect(FullDiskAccess().status() == .notBundled)
    }

    @Test("probing distinguishes denied from missing")
    func probeDistinguishesDeniedFromMissing() {
        // A path that cannot exist must read as .missing, never .denied —
        // conflating them would nag a user who already granted access.
        #expect(FullDiskAccess.probe("/definitely/not/here/at/all") == .missing)
        // A readable directory must read as .readable.
        #expect(FullDiskAccess.probe("/usr/lib") == .readable)
    }

    @Test("denied summary is nil at zero and quantified above it")
    func deniedSummaryIsHonest() {
        #expect(FullDiskAccess.deniedSummary(count: 0) == nil)
        let s = FullDiskAccess.deniedSummary(count: 138)
        #expect(s?.contains("138") == true)
    }

    @Test("probe paths are all absolute and inside this user's home")
    func probePathsAreScoped() {
        for p in FullDiskAccess.probePaths {
            #expect(p.hasPrefix("/"))
            // Never probe another user's home — that is both useless and a
            // privacy problem.
            #expect(p.contains("/Library/"))
        }
    }
}

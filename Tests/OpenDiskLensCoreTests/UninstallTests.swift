// No `import Foundation` here — see Fixtures.swift for why.
import Testing
@testable import OpenDiskLensCore

@Suite("App uninstaller")
struct UninstallTests {

    @Test("finds the app's own leftovers")
    func findsRealLeftovers() throws {
        let f = try UninstallFixture()
        defer { f.destroy() }

        let found = f.index().leftovers(for: f.app())
        let paths = found.map(\.path)

        for expected in ["Application Support/com.opendisklens.dummyvictim",
                         "Caches/com.opendisklens.dummyvictim",
                         "Preferences/com.opendisklens.dummyvictim.plist",
                         "Saved Application State/com.opendisklens.dummyvictim.savedState",
                         "Containers/com.opendisklens.dummyvictim"] {
            #expect(paths.contains { $0.hasSuffix(expected) },
                    "missing leftover: \(expected)")
        }
    }

    @Test("never selects a decoy that only resembles the app")
    func decoysAreNotSelected() throws {
        let f = try UninstallFixture()
        defer { f.destroy() }

        let found = f.index().leftovers(for: f.app())
        let plan = UninstallPlan(app: f.app(), leftovers: found)

        // Each of these is a real-world false positive that has bitten other
        // uninstallers. None may end up ticked.
        for decoy in ["com.opendisklenser.other",       // different vendor, shared prefix
                      "com.opendisklensapp.thing",      // vendor boundary
                      "group.com.apple.notes",      // shared container
                      "com.google.Chrome",          // shared vendor container
                      "org.videolan.vlc",           // unrelated
                      "net.opendisklens.dummyvictim"] { // lookalike id, different TLD
            #expect(!plan.selected.contains { $0.contains(decoy) },
                    "decoy was selected: \(decoy)")
        }
    }

    @Test("everything proposed lives inside the fixture")
    func neverEscapesTheFixture() throws {
        let f = try UninstallFixture()
        defer { f.destroy() }

        let found = f.index().leftovers(for: f.app())
        #expect(!found.isEmpty)
        // Compare against the canonical root: leftovers are canonicalized, and on
        // macOS $TMPDIR resolves /var -> /private/var, so the raw fixture path is
        // a different spelling of the same directory.
        let root = Trasher.canonicalPath(f.base.path)
        // The strongest guarantee in this suite: a bad glob cannot reach outside
        // the fixture, so it can never propose deleting anything real.
        for leftover in found {
            #expect(leftover.path.hasPrefix(root),
                    "escaped the fixture: \(leftover.path)")
        }
    }

    @Test("confidence tiers are assigned as documented")
    func confidenceTiers() throws {
        let f = try UninstallFixture()
        defer { f.destroy() }

        let found = f.index().leftovers(for: f.app())
        let exact = found.first { $0.path.hasSuffix("Caches/com.opendisklens.dummyvictim") }
        #expect(exact?.confidence == .exact)

        // Same vendor prefix, different product.
        let sibling = found.first { $0.path.hasSuffix("Caches/com.opendisklens.sidekick") }
        #expect(sibling?.confidence == .vendor)

        // A name-tier match is reported but never pre-selected.
        for leftover in found where leftover.confidence == .name {
            let plan = UninstallPlan(app: f.app(), leftovers: found)
            #expect(!plan.selected.contains(leftover.path))
        }
    }

    @Test("a system app is refused outright")
    func systemAppRefused() throws {
        let f = try UninstallFixture()
        defer { f.destroy() }

        let plan = UninstallPlan(app: f.app(system: true), leftovers: [])
        #expect(plan.canProceed == false)
        #expect(plan.refusal == .systemProtected)
        // Nothing is queued, not even the bundle.
        #expect(plan.removalItems().isEmpty)
        #expect(plan.selected.isEmpty)
    }

    @Test("a running app is refused until it is quit")
    func runningAppRefused() throws {
        let f = try UninstallFixture()
        defer { f.destroy() }

        let plan = UninstallPlan(app: f.app(running: true), leftovers: [])
        #expect(plan.canProceed == false)
        #expect(plan.refusal == .running(appName: "DummyVictim"))
        #expect(plan.removalItems().isEmpty)
    }

    @Test("system-wide items are flagged as needing an administrator")
    func systemItemsNeedAdmin() throws {
        let f = try UninstallFixture()
        defer { f.destroy() }

        let found = f.index().leftovers(for: f.app())
        let daemon = found.first { $0.path.contains("LaunchDaemons") }
        #expect(daemon?.requiresAdmin == true)
        #expect(UninstallPlan(app: f.app(), leftovers: found).requiresAdmin())
    }

    @Test("the queued total equals the total the user agreed to")
    func totalsAgree() throws {
        let f = try UninstallFixture()
        defer { f.destroy() }

        let app = f.app()
        let plan = UninstallPlan(app: app, leftovers: f.index().leftovers(for: app))
        let queued = plan.removalItems().reduce(Int64(0)) { $0 + $1.onDisk }
        // If these ever diverge, the confirmation sheet is lying about the
        // number the user is about to approve.
        #expect(queued == plan.reclaimableBytes())
        #expect(queued > 0)
    }

    @Test("vendor prefix respects component boundaries")
    func vendorPrefixBoundaries() {
        // com.opendisklens owns com.opendisklens.anything...
        #expect(LeftoverIndex.hasVendorPrefix("com.opendisklens.other", of: "com.opendisklens.app"))
        // ...but not com.opendisklensapp, which is a different vendor.
        #expect(!LeftoverIndex.hasVendorPrefix("com.opendisklensapp", of: "com.opendisklens.app"))
        #expect(!LeftoverIndex.hasVendorPrefix("com.opendisklenser.x", of: "com.opendisklens.app"))
        // A single-component id identifies no vendor at all.
        #expect(!LeftoverIndex.hasVendorPrefix("com.anything", of: "standalone"))
    }

    @Test("generic app names are not used for matching")
    func genericNamesRejected() {
        // "Notes" would otherwise match half of ~/Library.
        #expect(LeftoverIndex.nameToken("Notes") == nil)
        #expect(LeftoverIndex.nameToken("Mail") == nil)
        #expect(LeftoverIndex.nameToken("Player") == nil)
        // Short names are rejected regardless of how distinctive they look.
        #expect(LeftoverIndex.nameToken("Zed") == nil)
        // A long, distinctive name is usable.
        #expect(LeftoverIndex.nameToken("DummyVictim") == "dummyvictim")
    }
}

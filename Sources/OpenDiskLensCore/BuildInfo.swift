import Foundation

/// Facts about how this copy of OpenDiskLens was built and what it can see.
///
/// Read from `Bundle.main` so the values come from the hand-assembled
/// `Contents/Info.plist` — which is also what makes the app addable to the
/// Full Disk Access list in the first place.
public struct BuildInfo: Sendable {
    public let bundleIdentifier: String?
    public let shortVersion: String?
    public let isBundled: Bool

    public init() {
        let b = Bundle.main
        self.bundleIdentifier = b.bundleIdentifier
        self.shortVersion = b.infoDictionary?["CFBundleShortVersionString"] as? String
        // A bare SwiftPM binary has no Info.plist and therefore no bundle id;
        // TCC cannot grant Full Disk Access to it at all.
        self.isBundled = b.bundleIdentifier != nil
    }
}

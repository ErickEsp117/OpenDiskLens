import Foundation

/// How sure we are that an item belongs to the app being removed.
///
/// This is the whole safety story of the uninstaller. Deleting a folder that
/// merely *looks* related is the one failure users never forgive, so confidence is
/// visible in the UI and only the top two tiers are ever pre-selected.
public enum MatchConfidence: Int, Sendable, Comparable, CaseIterable {
    /// The path names the app's bundle identifier exactly. Effectively certain.
    case exact = 3
    /// The path carries the vendor's reverse-DNS prefix (`com.vendor.*`).
    case vendor = 2
    /// Only the app's name appears. A suggestion, never pre-selected.
    case name = 1

    public static func < (a: Self, b: Self) -> Bool { a.rawValue < b.rawValue }

    /// Whether OpenDiskLens may tick this box for the user.
    public var isPreselectable: Bool { self >= .vendor }

    public var label: String {
        switch self {
        case .exact: "Exact match"
        case .vendor: "Same developer"
        case .name: "Name only — check before removing"
        }
    }
}

/// One file or folder left behind by an app.
public struct Leftover: Sendable, Identifiable, Hashable {
    public var id: String { path }
    public let path: String
    public let confidence: MatchConfidence
    public let onDisk: Int64
    /// Lives outside the user's home, so removing it needs an administrator.
    public let requiresAdmin: Bool
    /// What this item is, in words the user can act on.
    public let kind: String
}

/// Finds what an app leaves behind.
///
/// Every search root is injectable so tests can point the whole catalog at a
/// fixture. A test that swept the real `~/Library` would be both slow and, the
/// first time a glob was wrong, destructive.
public struct LeftoverIndex: Sendable {

    /// A place to look, relative to a root, plus what a hit means.
    struct Pattern: Sendable {
        let subpath: String
        let kind: String
        /// Match the bundle id / name against the *whole* file name, not a prefix.
        /// `~/Library/Preferences/com.acme.app.plist` is an exact hit;
        /// `com.acme.apple.plist` must not be.
        let wholeNameOnly: Bool

        init(_ subpath: String, _ kind: String, wholeNameOnly: Bool = false) {
            self.subpath = subpath
            self.kind = kind
            self.wholeNameOnly = wholeNameOnly
        }
    }

    static let userPatterns: [Pattern] = [
        Pattern("Library/Application Support", "Application data"),
        Pattern("Library/Containers", "Sandbox container"),
        Pattern("Library/Group Containers", "Shared container"),
        Pattern("Library/Caches", "Cache"),
        Pattern("Library/HTTPStorages", "Web storage"),
        Pattern("Library/Preferences", "Preferences"),
        Pattern("Library/Preferences/ByHost", "Preferences (per host)"),
        Pattern("Library/Saved Application State", "Saved window state"),
        Pattern("Library/WebKit", "Web data"),
        Pattern("Library/Cookies", "Cookies"),
        Pattern("Library/Logs", "Logs"),
        Pattern("Library/Application Scripts", "Application scripts"),
        Pattern("Library/LaunchAgents", "Login item"),
    ]

    static let systemPatterns: [Pattern] = [
        Pattern("Library/Application Support", "Application data (all users)"),
        Pattern("Library/Caches", "Cache (all users)"),
        Pattern("Library/Preferences", "Preferences (all users)"),
        Pattern("Library/LaunchAgents", "Login item (all users)"),
        Pattern("Library/LaunchDaemons", "Background service"),
        Pattern("Library/PrivilegedHelperTools", "Privileged helper"),
        Pattern("private/var/db/receipts", "Installer receipt"),
    ]

    /// Group containers that several unrelated apps share.
    ///
    /// A vendor-prefix match on these would take an entire office suite's data
    /// with one app. Anything here requires an `.exact` match to be reported at
    /// all — and a group container is shared by definition, so even then it is
    /// only ever a `.name`-tier suggestion.
    static let sharedContainerPrefixes = [
        "group.com.apple", "com.apple",
        "com.google", "com.microsoft", "com.adobe", "com.valvesoftware",
        "com.docker", "com.jetbrains", "UBF8T346G9",   // Microsoft Office team id
    ]

    /// Words too generic to identify an app by name.
    ///
    /// Without this, an app called "Notes", "Music" or "Player" matches half of
    /// `~/Library`.
    static let genericNameTokens: Set<String> = [
        "notes", "music", "photos", "files", "mail", "safari", "player", "video",
        "audio", "image", "editor", "viewer", "reader", "browser", "monitor",
        "manager", "helper", "update", "updater", "installer", "service", "agent",
        "system", "server", "client", "desktop", "mobile", "cloud", "drive",
    ]

    /// Home directory to search. Injectable for tests.
    public var homeRoot: String
    /// Filesystem root for system-wide locations. Injectable for tests.
    public var systemRoot: String

    public init(homeRoot: String? = nil, systemRoot: String = "/") {
        self.homeRoot = homeRoot ?? NSHomeDirectory()
        self.systemRoot = systemRoot
    }

    /// Everything that appears to belong to `app`, each tagged with a confidence.
    ///
    /// Blocking: stats every candidate. Keep it off the main thread.
    public func leftovers(for app: InstalledApp) -> [Leftover] {
        var found: [String: Leftover] = [:]   // canonical path -> best match

        for pattern in Self.userPatterns {
            collect(pattern: pattern, root: homeRoot, requiresAdmin: false,
                    app: app, into: &found)
        }
        for pattern in Self.systemPatterns {
            collect(pattern: pattern, root: systemRoot, requiresAdmin: true,
                    app: app, into: &found)
        }

        // Never propose the bundle itself here; the plan handles it separately.
        let bundle = Trasher.canonicalPath(app.bundlePath)
        found.removeValue(forKey: bundle)

        return found.values.sorted {
            $0.confidence != $1.confidence
                ? $0.confidence > $1.confidence
                : $0.onDisk > $1.onDisk
        }
    }

    private func collect(
        pattern: Pattern, root: String, requiresAdmin: Bool,
        app: InstalledApp, into found: inout [String: Leftover]
    ) {
        let directory = root.hasSuffix("/")
            ? root + pattern.subpath
            : root + "/" + pattern.subpath
        guard let entries = try? FileManager.default.contentsOfDirectory(atPath: directory) else {
            return
        }

        for entry in entries {
            guard let confidence = classify(entry: entry, app: app, pattern: pattern) else {
                continue
            }
            let path = directory + "/" + entry
            let canonical = Trasher.canonicalPath(path)

            // A path can be reached by more than one pattern; keep the strongest
            // verdict rather than whichever happened to be checked last.
            if let existing = found[canonical], existing.confidence >= confidence { continue }

            found[canonical] = Leftover(
                path: canonical,
                confidence: confidence,
                onDisk: Self.sizeOnDisk(canonical),
                requiresAdmin: requiresAdmin,
                kind: pattern.kind)
        }
    }

    /// The confidence of a single directory entry, or nil for no match.
    func classify(entry: String, app: InstalledApp, pattern: Pattern) -> MatchConfidence? {
        let stem = Self.stripKnownSuffixes(entry)

        if let id = app.bundleIdentifier {
            if stem.caseInsensitiveCompare(id) == .orderedSame { return .exact }

            // Shared containers are never claimed by one app on a prefix match.
            if Self.isSharedContainer(stem) { return nil }

            if !pattern.wholeNameOnly, Self.hasVendorPrefix(stem, of: id) { return .vendor }
        }

        // Name tier: a distinctive token, long enough and not a dictionary word.
        if let token = Self.nameToken(app.name),
           stem.lowercased().contains(token) {
            return .name
        }
        return nil
    }

    /// Trailing pieces that decorate a bundle id in a file name.
    static func stripKnownSuffixes(_ entry: String) -> String {
        var stem = entry
        for suffix in [".plist", ".savedState", ".binarycookies", ".bom", ".sfl3", ".sfl2"] {
            if stem.hasSuffix(suffix) { stem.removeLast(suffix.count) }
        }
        return stem
    }

    /// True when `stem` is under the same vendor as `id`, by at least two
    /// reverse-DNS components.
    ///
    /// Two components is the threshold that makes this safe: `com.` alone would
    /// match every app on the machine, while `com.acme` genuinely identifies a
    /// vendor. The boundary check matters as much — `com.acme` must not match
    /// `com.acmecorp`.
    static func hasVendorPrefix(_ stem: String, of id: String) -> Bool {
        let parts = id.lowercased().split(separator: ".")
        guard parts.count >= 2 else { return false }
        let vendor = parts[0...1].joined(separator: ".")
        let lower = stem.lowercased()
        guard lower.hasPrefix(vendor) else { return false }
        if lower.count == vendor.count { return true }
        // Only a component boundary counts.
        return lower[lower.index(lower.startIndex, offsetBy: vendor.count)] == "."
    }

    static func isSharedContainer(_ stem: String) -> Bool {
        let lower = stem.lowercased()
        return sharedContainerPrefixes.contains { lower.hasPrefix($0.lowercased()) }
    }

    /// A name distinctive enough to match on, lowercased — or nil.
    static func nameToken(_ name: String) -> String? {
        let cleaned = name.lowercased()
            .components(separatedBy: CharacterSet.alphanumerics.inverted)
            .max(by: { $0.count < $1.count }) ?? ""
        // Five characters is the shortest that is not routinely a coincidence.
        guard cleaned.count >= 5, !genericNameTokens.contains(cleaned) else { return nil }
        return cleaned
    }

    /// Allocated size of a file, or of a whole directory tree.
    static func sizeOnDisk(_ path: String) -> Int64 {
        var st = stat()
        guard lstat(path, &st) == 0 else { return 0 }
        if st.st_mode & S_IFMT == S_IFDIR {
            return ScanEngine().scan(rootPath: path).totalOnDisk
        }
        // st_blocks is 512-byte units regardless of the volume's block size.
        return Int64(st.st_blocks) * 512
    }
}

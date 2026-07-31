import AppKit
import Darwin
import Foundation

/// An installed application.
public struct InstalledApp: Sendable, Identifiable, Hashable {
    public var id: String { bundlePath }

    public let bundlePath: String
    public let name: String
    /// Nil for a malformed bundle. Without it, only name-based (low confidence)
    /// leftover matching is possible, which the UI must reflect.
    public let bundleIdentifier: String?
    public let version: String?
    public let category: String?

    /// From the Mac App Store (`Contents/_MASReceipt/receipt` exists).
    public let isAppStore: Bool
    /// Ships an Electron framework, so its caches are usually enormous.
    public let isElectron: Bool
    /// Protected by SIP or living in a system location. Never removable.
    public let isSystem: Bool
    /// Running right now. Must be quit before its bundle can be moved.
    public let isRunning: Bool
    /// The bundle's own size on disk. Excludes leftovers.
    public let bundleBytes: Int64
    public let lastOpened: Date?

    /// Whether OpenDiskLens will offer to uninstall it at all.
    public var isRemovable: Bool { !isSystem }
}

/// Finds installed applications by walking the standard locations.
///
/// Directory enumeration rather than Spotlight: `mdfind` misses apps on volumes
/// with indexing disabled and inside excluded directories, and an uninstaller
/// that cannot see an app is worse than useless — it implies the app is gone.
public struct AppInventory: Sendable {

    /// Where applications live. `/System/Applications` is included on purpose:
    /// those apps must be *visible* and clearly marked unremovable rather than
    /// silently missing, so the list matches what the user sees in Finder.
    public static func defaultSearchPaths() -> [String] {
        [
            "/Applications",
            "/Applications/Utilities",
            NSHomeDirectory() + "/Applications",
            "/System/Applications",
            "/System/Applications/Utilities",
        ]
    }

    /// Paths whose contents can never be removed, whatever their flags say.
    static let systemPrefixes = ["/System/", "/usr/", "/bin/", "/sbin/", "/Library/Apple/"]

    public var searchPaths: [String]

    public init(searchPaths: [String]? = nil) {
        self.searchPaths = searchPaths ?? Self.defaultSearchPaths()
    }

    /// Blocking. Reads one `Info.plist` per app plus a size walk each, so callers
    /// must keep it off the main thread.
    public func scan() -> [InstalledApp] {
        let running = Self.runningBundlePaths()
        var apps: [InstalledApp] = []
        var seen = Set<String>()

        for root in searchPaths {
            guard let entries = try? FileManager.default.contentsOfDirectory(atPath: root) else {
                continue
            }
            for entry in entries where entry.hasSuffix(".app") {
                let path = root + "/" + entry
                // /Applications/Utilities is reached both directly and as a child
                // of /Applications, so the same bundle can appear twice.
                guard seen.insert(path).inserted else { continue }
                if let app = Self.describe(bundlePath: path, running: running) {
                    apps.append(app)
                }
            }
        }
        return apps.sorted { $0.bundleBytes > $1.bundleBytes }
    }

    /// Reads one bundle.
    static func describe(bundlePath: String, running: Set<String>) -> InstalledApp? {
        let fm = FileManager.default
        let plistPath = bundlePath + "/Contents/Info.plist"
        guard let data = fm.contents(atPath: plistPath),
              let plist = try? PropertyListSerialization.propertyList(
                from: data, options: [], format: nil) as? [String: Any]
        else {
            // A directory ending in .app with no readable Info.plist is not an app
            // we should offer to uninstall.
            return nil
        }

        let fallbackName = ((bundlePath as NSString).lastPathComponent as NSString)
            .deletingPathExtension
        let name = (plist["CFBundleDisplayName"] as? String)
            ?? (plist["CFBundleName"] as? String)
            ?? fallbackName

        let scan = ScanEngine().scan(rootPath: bundlePath)

        return InstalledApp(
            bundlePath: bundlePath,
            name: name,
            bundleIdentifier: plist["CFBundleIdentifier"] as? String,
            version: plist["CFBundleShortVersionString"] as? String,
            category: plist["LSApplicationCategoryType"] as? String,
            isAppStore: fm.fileExists(atPath: bundlePath + "/Contents/_MASReceipt/receipt"),
            isElectron: fm.fileExists(
                atPath: bundlePath + "/Contents/Frameworks/Electron Framework.framework"),
            isSystem: isSystemBundle(bundlePath),
            isRunning: running.contains(canonical(bundlePath)),
            bundleBytes: scan.totalOnDisk,
            lastOpened: lastOpenedDate(bundlePath))
    }

    /// System-owned either by location or by the SIP flag on the bundle itself.
    static func isSystemBundle(_ path: String) -> Bool {
        let canonicalPath = canonical(path)
        if systemPrefixes.contains(where: { canonicalPath.hasPrefix($0) }) { return true }

        // SF_RESTRICTED (sys/stat.h:341, "entitlement required for writing") is
        // the real SIP signal. The `com.apple.rootless` xattr only marks a small
        // specifically-tagged subset, so checking it alone would miss most of it.
        var st = stat()
        guard lstat(canonicalPath, &st) == 0 else { return false }
        let restricted: UInt32 = 0x0008_0000   // SF_RESTRICTED
        let noUnlink: UInt32 = 0x0000_0010     // SF_NOUNLINK, sys/stat.h
        return st.st_flags & (restricted | noUnlink) != 0
    }

    /// Bundle paths of every running application.
    ///
    /// `NSRunningApplication` is what an unprivileged, unentitled app can actually
    /// see. Detecting *open file handles* of other processes would need
    /// `proc_pidinfo` against processes we do not own, which requires root — so
    /// OpenDiskLens cannot know whether some other program is holding a file open, and
    /// the UI says so rather than implying a guarantee.
    static func runningBundlePaths() -> Set<String> {
        var paths = Set<String>()
        for app in NSWorkspace.shared.runningApplications {
            guard let url = app.bundleURL else { continue }
            paths.insert(canonical(url.path(percentEncoded: false)))
        }
        return paths
    }

    /// Best-effort "last used", from the volume's date-last-used attribute that
    /// LaunchServices maintains.
    ///
    /// A hint, not a fact: it is absent on some volumes and can be updated by
    /// indexing rather than by a human opening the app.
    static func lastOpenedDate(_ path: String) -> Date? {
        let url = URL(filePath: path)
        if let values = try? url.resourceValues(forKeys: [.contentAccessDateKey]),
           let date = values.contentAccessDate {
            return date
        }
        return nil
    }

    static func canonical(_ path: String) -> String {
        Trasher.canonicalPath(path)
    }
}

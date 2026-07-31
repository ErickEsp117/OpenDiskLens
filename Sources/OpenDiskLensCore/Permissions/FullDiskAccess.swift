import Darwin
import Foundation

/// Whether this process can actually read the whole disk.
public enum FullDiskAccessStatus: Sendable, Equatable {
    /// Every probe succeeded — the grant is real and in effect.
    case granted
    /// Probes failed with EPERM/EACCES. The grant is missing or not in effect.
    case denied
    /// Running from a bare binary with no bundle identity, which TCC cannot
    /// grant at all.
    case notBundled
}

/// Detects and explains Full Disk Access.
///
/// This matters more than it looks. System Settings can show the toggle ON while
/// the process still gets `EPERM` — after a rebuild changes an ad-hoc signature,
/// macOS treats the app as a different program but leaves the stale row visible.
/// So the only trustworthy signal is an actual read attempt, not a settings
/// lookup, and there is no API that reports the grant directly.
public struct FullDiskAccess: Sendable {

    /// Paths readable *only* with Full Disk Access.
    ///
    /// Several are probed because any single one can be absent on a given Mac —
    /// `~/Library/Mail` does not exist if Mail was never opened, and treating
    /// "not there" as "denied" would nag a user who already granted access.
    public static let probePaths: [String] = [
        NSHomeDirectory() + "/Library/Mail",
        NSHomeDirectory() + "/Library/Safari",
        NSHomeDirectory() + "/Library/Messages",
        NSHomeDirectory() + "/Library/Application Support/com.apple.TCC",
        NSHomeDirectory() + "/Library/Application Support/AddressBook",
        NSHomeDirectory() + "/Library/Cookies",
    ]

    public init() {}

    /// Probes the filesystem and reports what this process can really do.
    public func status() -> FullDiskAccessStatus {
        guard Bundle.main.bundleIdentifier != nil else { return .notBundled }

        for path in Self.probePaths {
            if Self.probe(path) == .readable { return .granted }  // one success settles it
        }
        // Either something was explicitly denied, or every probe path is absent
        // on this Mac. Both report .denied: we have no evidence of full access,
        // and claiming it without evidence is exactly the lie this type exists
        // to prevent.
        return .denied
    }

    public enum ProbeResult: Sendable { case readable, denied, missing }

    /// Distinguishes "not allowed" from "not there".
    ///
    /// `opendir` is used rather than `access(2)`: TCC denies the *open*, while
    /// `access` can report success for a path the sandbox/TCC will still refuse.
    public static func probe(_ path: String) -> ProbeResult {
        guard let dir = path.withCString({ opendir($0) }) else {
            switch errno {
            case EPERM, EACCES: return .denied
            case ENOENT, ENOTDIR: return .missing
            default: return .missing
            }
        }
        closedir(dir)
        return .readable
    }

    /// Deep link to the Full Disk Access pane.
    ///
    /// This URL family is undocumented and its anchor names have changed between
    /// releases, so callers must treat a failed open as normal and fall back to
    /// `manualInstructions`.
    public static let settingsURL = URL(
        string: "x-apple.systempreferences:com.apple.settings.PrivacySecurity.extension?Privacy_AllFiles"
    )

    public static let manualInstructions = """
        Open System Settings → Privacy & Security → Full Disk Access, \
        click +, and choose OpenDiskLens.
        """

    /// How much of a scan was invisible, so the UI can quantify the cost of not
    /// granting access instead of showing a vague warning.
    public static func deniedSummary(count: Int) -> String? {
        guard count > 0 else { return nil }
        return "\(count) folder\(count == 1 ? "" : "s") could not be read — "
            + "their contents are missing from these totals."
    }
}

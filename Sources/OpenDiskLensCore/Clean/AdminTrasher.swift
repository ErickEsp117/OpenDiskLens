import Foundation

/// Why an item cannot be removed with elevated rights.
public enum AdminRefusal: Sendable, Equatable {
    /// Not under any directory this type is allowed to touch.
    case outsideAllowlist(String)
    /// The path contains characters that must never reach a shell.
    case unsafeCharacters(String)
    /// Resolving symlinks moved it out of the allowlist.
    case escapesAfterCanonicalization(from: String, to: String)
    /// It does not exist.
    case missing(String)

    public var message: String {
        switch self {
        case .outsideAllowlist(let path):
            "\(path) is not in a location OpenDiskLens will touch with administrator rights."
        case .unsafeCharacters(let path):
            "\(path) contains characters that cannot be handled safely."
        case .escapesAfterCanonicalization(let from, let to):
            "\(from) resolves to \(to), which is outside the allowed locations."
        case .missing(let path):
            "\(path) no longer exists."
        }
    }
}

public struct AdminRemovalOutcome: Sendable {
    public let moved: [TrashedItem]
    public let failed: [TrashFailure]
    public let refused: [AdminRefusal]
    /// True when the user dismissed the password prompt.
    public let cancelledByUser: Bool
}

/// Removes root-owned leftovers by asking the user for administrator rights.
///
/// This exists because an app's droppings under `/Library` — launch daemons,
/// privileged helpers, all-users support folders — are owned by root, so the
/// ordinary Trash path fails with EPERM and those gigabytes stay forever.
///
/// It is deliberately the most constrained code in OpenDiskLens. A real privileged
/// helper (`SMAppService.daemon`) needs a Developer ID team identifier, which a
/// self-signed build does not have, so the only route left is AppleScript's
/// `do shell script … with administrator privileges`. That runs a *shell string*
/// as root, which is a command-injection vector if a filename ever reaches it
/// unescaped. Five rules contain that:
///
/// 1. Only paths under `allowedParents` are eligible, checked *after* `realpath`
///    so a symlink cannot smuggle something in from elsewhere.
/// 2. Paths containing control characters, newlines or `..` are refused outright
///    rather than escaped — nothing legitimate needs them.
/// 3. The command is only ever `/bin/mv`. There is no `rm` anywhere in this file,
///    so even a total escaping failure cannot destroy data — it can only move it.
/// 4. The destination is always the user's Trash, so every action stays reversible.
/// 5. Each path is quoted for the shell and then escaped again for AppleScript,
///    in that order, by the two functions below.
public struct AdminTrasher: Sendable {

    /// The only places elevated removal is permitted.
    ///
    /// Every entry is a directory where third-party installers legitimately leave
    /// root-owned files. `/System`, `/usr`, `/bin` and the rest are absent on
    /// purpose and must never be added: they are the operating system.
    public static let allowedParents: [String] = [
        "/Library/Application Support",
        "/Library/Caches",
        "/Library/Preferences",
        "/Library/LaunchAgents",
        "/Library/LaunchDaemons",
        "/Library/PrivilegedHelperTools",
        "/Library/Logs",
        "/Library/Extensions",
        "/Library/Internet Plug-Ins",
        "/Library/Audio/Plug-Ins",
        "/Library/QuickLook",
        "/Library/Services",
        "/private/var/db/receipts",
    ]

    public init() {}

    // MARK: - Vetting

    /// Splits candidates into what may be removed and what is refused, without
    /// asking for a password or touching anything.
    ///
    /// The UI calls this to build its dry-run preview, so a user always sees the
    /// exact list before authenticating.
    public func vet(_ paths: [String]) -> (allowed: [String], refused: [AdminRefusal]) {
        var allowed: [String] = []
        var refused: [AdminRefusal] = []

        for path in paths {
            guard Self.isShellSafe(path) else {
                refused.append(.unsafeCharacters(path))
                continue
            }
            guard Self.isUnderAllowedParent(path) else {
                refused.append(.outsideAllowlist(path))
                continue
            }

            // Canonicalize, then re-check. A symlink inside an allowed directory
            // pointing at /System would otherwise pass the first check and hand
            // root a path to the operating system.
            let canonical = Trasher.canonicalPath(path)
            guard FileManager.default.fileExists(atPath: canonical) else {
                refused.append(.missing(path))
                continue
            }
            guard Self.isShellSafe(canonical) else {
                refused.append(.unsafeCharacters(canonical))
                continue
            }
            guard Self.isUnderAllowedParent(canonical) else {
                refused.append(.escapesAfterCanonicalization(from: path, to: canonical))
                continue
            }
            allowed.append(canonical)
        }
        return (allowed, refused)
    }

    /// Under one of `allowedParents`, and never the parent directory itself.
    static func isUnderAllowedParent(_ path: String) -> Bool {
        let target = Trasher.withoutTrailingSlashes(path)
        return allowedParents.contains { parent in
            // Strictly *inside*: removing /Library/Caches itself is never allowed.
            target.hasPrefix(parent + "/") && target.count > parent.count + 1
        }
    }

    /// Rejects anything that has no business in a path we hand to a shell.
    ///
    /// Refusing is safer than escaping: a filename with a newline is already
    /// pathological, and the cost of declining it is a message, while the cost of
    /// mis-escaping it is running arbitrary code as root.
    static func isShellSafe(_ path: String) -> Bool {
        guard path.hasPrefix("/"), !path.isEmpty else { return false }
        if path.contains("..") { return false }
        for scalar in path.unicodeScalars {
            // Control characters, including newline, tab and NUL.
            if scalar.value < 0x20 || scalar.value == 0x7F { return false }
        }
        return true
    }

    // MARK: - Escaping

    /// Wraps a path in single quotes for `/bin/sh`.
    ///
    /// Inside single quotes the shell interprets nothing at all, so the only case
    /// to handle is a literal single quote: close the string, emit an escaped
    /// quote, reopen. This is the standard POSIX idiom.
    static func shellQuoted(_ path: String) -> String {
        "'" + path.replacingOccurrences(of: "'", with: "'\\''") + "'"
    }

    /// Escapes a finished shell command for embedding in an AppleScript string
    /// literal, which understands `\` and `"`.
    ///
    /// Order matters: backslashes first, or the escapes added for quotes would
    /// themselves be escaped a second time.
    static func appleScriptQuoted(_ command: String) -> String {
        let escaped = command
            .replacingOccurrences(of: "\\", with: "\\\\")
            .replacingOccurrences(of: "\"", with: "\\\"")
        return "\"" + escaped + "\""
    }

    // MARK: - Removal

    /// Moves vetted items into the user's Trash as root, after one password prompt.
    ///
    /// Blocking, and must run on the main thread: `NSAppleScript` presents the
    /// authentication panel.
    @MainActor
    public func removeWithAdminRights(_ paths: [String]) -> AdminRemovalOutcome {
        let (allowed, refused) = vet(paths)
        guard !allowed.isEmpty else {
            return AdminRemovalOutcome(moved: [], failed: [], refused: refused,
                                       cancelledByUser: false)
        }

        let trashDirectory = NSHomeDirectory() + "/.Trash"
        var commands: [String] = []
        var expected: [TrashedItem] = []

        for path in allowed {
            let destination = Self.uniqueTrashPath(for: path, in: trashDirectory)
            // /bin/mv, with an explicit `--` so a path can never be read as a flag.
            // No `rm` appears anywhere in this file by design.
            commands.append("/bin/mv -f -- \(Self.shellQuoted(path)) \(Self.shellQuoted(destination))")
            expected.append(TrashedItem(originalPath: path, trashedPath: destination))
        }

        // `set -e` so the first failure stops the batch instead of continuing
        // blindly with elevated rights.
        let script = "do shell script "
            + Self.appleScriptQuoted("set -e; " + commands.joined(separator: "; "))
            + " with administrator privileges"

        var errorInfo: NSDictionary?
        _ = NSAppleScript(source: script)?.executeAndReturnError(&errorInfo)

        if let errorInfo {
            let code = (errorInfo[NSAppleScript.errorNumber] as? Int) ?? 0
            // -128 is userCanceledErr: the user dismissed the password panel.
            let cancelled = code == -128
            let message = (errorInfo[NSAppleScript.errorMessage] as? String)
                ?? "Authentication failed."
            return AdminRemovalOutcome(
                moved: [], refusedFailures: allowed, message: message,
                refused: refused, cancelledByUser: cancelled)
        }

        // Trust nothing: confirm each move actually happened.
        let fm = FileManager.default
        var moved: [TrashedItem] = []
        var failed: [TrashFailure] = []
        for item in expected {
            if !fm.fileExists(atPath: item.originalPath),
               fm.fileExists(atPath: item.trashedPath) {
                moved.append(item)
            } else {
                failed.append(TrashFailure(
                    path: item.originalPath, domain: Trasher.errorDomain, code: 2,
                    message: "The elevated move reported success but the item did not arrive "
                        + "in the Trash."))
            }
        }
        return AdminRemovalOutcome(moved: moved, failed: failed, refused: refused,
                                   cancelledByUser: false)
    }

    /// A destination in the Trash that is not already taken.
    ///
    /// `mv` overwrites silently, so a collision with something already in the
    /// Trash would destroy it — the one way this path could still lose data.
    static func uniqueTrashPath(for path: String, in trashDirectory: String) -> String {
        let name = (path as NSString).lastPathComponent
        let base = trashDirectory + "/" + name
        guard FileManager.default.fileExists(atPath: base) else { return base }

        let stem = (name as NSString).deletingPathExtension
        let ext = (name as NSString).pathExtension
        var index = 2
        while true {
            let candidate = ext.isEmpty
                ? "\(trashDirectory)/\(stem) \(index)"
                : "\(trashDirectory)/\(stem) \(index).\(ext)"
            if !FileManager.default.fileExists(atPath: candidate) { return candidate }
            index += 1
        }
    }
}

private extension AdminRemovalOutcome {
    /// Every item failed for the same reason — a failed or cancelled prompt.
    init(moved: [TrashedItem], refusedFailures: [String], message: String,
         refused: [AdminRefusal], cancelledByUser: Bool) {
        self.init(
            moved: moved,
            failed: refusedFailures.map {
                TrashFailure(path: $0, domain: Trasher.errorDomain, code: 3, message: message)
            },
            refused: refused,
            cancelledByUser: cancelledByUser)
    }
}

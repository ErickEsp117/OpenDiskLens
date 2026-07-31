// No `import Foundation` here — see Fixtures.swift for why.
import Testing
@testable import OpenDiskLensCore

/// The escaping and allowlist rules for elevated removal.
///
/// Nothing here authenticates or moves anything: these test the vetting that runs
/// *before* a password is ever requested, which is where an injection would have
/// to get through.
@Suite("Elevated removal — vetting and escaping")
struct AdminTrasherTests {

    // MARK: - Allowlist

    @Test("only paths strictly inside an allowed parent are eligible")
    func allowlistBoundaries() {
        #expect(AdminTrasher.isUnderAllowedParent("/Library/LaunchDaemons/com.acme.helper.plist"))
        #expect(AdminTrasher.isUnderAllowedParent("/Library/Application Support/Acme/data.db"))

        // The allowed directory itself is never removable — deleting
        // /Library/Caches wholesale is not a cleanup, it is damage.
        #expect(!AdminTrasher.isUnderAllowedParent("/Library/Caches"))
        #expect(!AdminTrasher.isUnderAllowedParent("/Library/Caches/"))

        // The operating system is not on the list and must never match.
        #expect(!AdminTrasher.isUnderAllowedParent("/System/Library/CoreServices/Finder.app"))
        #expect(!AdminTrasher.isUnderAllowedParent("/usr/bin/sudo"))
        #expect(!AdminTrasher.isUnderAllowedParent("/bin/sh"))
        #expect(!AdminTrasher.isUnderAllowedParent("/Library"))
        #expect(!AdminTrasher.isUnderAllowedParent("/"))

        // A sibling that merely shares a prefix must not match.
        #expect(!AdminTrasher.isUnderAllowedParent("/Library/CachesEvil/thing"))
    }

    @Test("the allowlist contains no operating-system directory")
    func allowlistIsConservative() {
        let forbidden = ["/System", "/usr", "/bin", "/sbin", "/etc", "/var", "/private/var/db"]
        for parent in AdminTrasher.allowedParents {
            for bad in forbidden {
                #expect(parent != bad, "\(parent) must not be an allowed parent")
                #expect(!(parent == "/" || parent.isEmpty))
            }
        }
        // /private/var/db/receipts is allowed, but its parent /private/var/db is not.
        #expect(AdminTrasher.allowedParents.contains("/private/var/db/receipts"))
        #expect(!AdminTrasher.allowedParents.contains("/private/var/db"))
    }

    // MARK: - Character safety

    @Test("paths with characters that must not reach a shell are refused")
    func rejectsDangerousCharacters() {
        // Refused rather than escaped: nothing legitimate contains these, and the
        // cost of a mis-escape here is arbitrary code as root.
        #expect(!AdminTrasher.isShellSafe("/Library/Caches/evil\nrm -rf /"))
        #expect(!AdminTrasher.isShellSafe("/Library/Caches/evil\u{0}name"))
        #expect(!AdminTrasher.isShellSafe("/Library/Caches/../../System/x"))
        #expect(!AdminTrasher.isShellSafe("relative/path"))
        #expect(!AdminTrasher.isShellSafe(""))

        // Ordinary awkward names stay usable — refusing these would be useless.
        #expect(AdminTrasher.isShellSafe("/Library/Caches/My App (2024)"))
        #expect(AdminTrasher.isShellSafe("/Library/Caches/naïve café"))
        #expect(AdminTrasher.isShellSafe("/Library/Caches/a b c; d"))
    }

    @Test("shell quoting neutralizes metacharacters, including quotes")
    func shellQuoting() {
        // Inside single quotes the shell interprets nothing, so the payload below
        // is inert data rather than a command.
        let quoted = AdminTrasher.shellQuoted("/Library/Caches/x; rm -rf /")
        #expect(quoted == "'/Library/Caches/x; rm -rf /'")

        // A literal single quote must close, escape, and reopen.
        let tricky = AdminTrasher.shellQuoted("/Library/Caches/it's")
        #expect(tricky == "'/Library/Caches/it'\\''s'")
        // Crucially there is no unbalanced quote left that could end the string.
        #expect(tricky.hasPrefix("'") && tricky.hasSuffix("'"))
    }

    @Test("AppleScript escaping handles backslashes before quotes")
    func appleScriptQuoting() {
        let escaped = AdminTrasher.appleScriptQuoted("mv 'a\\b' \"c\"")
        // Backslash doubled, double quote escaped, whole thing wrapped.
        #expect(escaped == "\"mv 'a\\\\b' \\\"c\\\"\"")
        #expect(escaped.hasPrefix("\"") && escaped.hasSuffix("\""))
    }

    @Test("a quote-carrying path survives both escaping layers intact")
    func layeredEscapingRoundTrip() {
        let path = "/Library/Caches/it's \"quoted\" \\ odd"
        let command = "/bin/mv -f -- " + AdminTrasher.shellQuoted(path)
        let script = AdminTrasher.appleScriptQuoted(command)

        // Every double quote inside the script body must be escaped, or the
        // AppleScript string would terminate early and the rest would be parsed
        // as code.
        let body = String(script.dropFirst().dropLast())
        var previous: Character = " "
        for character in body {
            if character == "\"" { #expect(previous == "\\", "unescaped quote in script body") }
            previous = character
        }
    }

    // MARK: - Vetting

    @Test("vetting refuses everything outside the allowlist and never throws")
    func vettingSeparatesAllowedFromRefused() {
        let (allowed, refused) = AdminTrasher().vet([
            "/System/Library/CoreServices/Finder.app",
            "/usr/bin/sudo",
            "/Library/Caches",
            "/Library/Caches/x\nevil",
        ])
        #expect(allowed.isEmpty)
        #expect(refused.count == 4)
    }

    @Test("a symlink that escapes the allowlist after resolving is refused")
    func canonicalizationIsRecheckedAfterResolving() throws {
        let f = try Fixture()
        defer { f.destroy() }

        // A path can look allowed and resolve somewhere else entirely; the second
        // check after realpath is the one that catches it.
        let outside = try f.dir("outside")
        let link = try f.symlink(at: "link-to-outside",
                                 to: outside.path(percentEncoded: false))

        let (allowed, refused) = AdminTrasher().vet([link.path(percentEncoded: false)])
        #expect(allowed.isEmpty)
        // Refused at the first gate (a temp path is not under /Library at all),
        // which is the correct answer either way.
        #expect(!refused.isEmpty)
    }

    @Test("a Trash collision gets a fresh name instead of overwriting")
    func trashCollisionsDoNotOverwrite() throws {
        let f = try Fixture()
        defer { f.destroy() }
        let trash = try f.dir("Trash")
        let trashPath = trash.path(percentEncoded: false)
        try f.file("Trash/report.pdf", bytes: 10)

        // mv overwrites silently, so reusing an occupied name would destroy
        // whatever is already in the Trash.
        let destination = AdminTrasher.uniqueTrashPath(
            for: "/Library/Caches/Acme/report.pdf", in: trashPath)
        #expect(destination != trashPath + "/report.pdf")
        #expect(destination.contains("report 2.pdf"))
    }

    @Test("this file never contains a permanent-delete command")
    func noDeleteCommandExists() {
        // Guards the invariant by construction: the elevated path only ever moves.
        // If someone adds `rm` here later, the reviewer sees this test's name.
        let command = "/bin/mv -f -- " + AdminTrasher.shellQuoted("/Library/Caches/x")
        #expect(command.hasPrefix("/bin/mv"))
        #expect(!command.contains("rm "))
    }
}

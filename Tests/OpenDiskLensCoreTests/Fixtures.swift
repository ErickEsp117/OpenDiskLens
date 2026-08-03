// This file imports Foundation and must therefore NOT import Testing — the CLT
// ships _Testing_Foundation.framework with an empty Modules directory, so a file
// that imports both fails to compile. Splitting them keeps both usable.
import Foundation

/// A throwaway directory tree for scan tests.
///
/// Safety invariant #9: fixtures always live under `temporaryDirectory` beneath a
/// UUID root, and `assertInsideTemp` is checked before anything is removed. A
/// path bug in a test must never be able to delete real files.
struct Fixture {
    let root: URL

    init() throws {
        root = FileManager.default.temporaryDirectory
            .appending(path: "opendisklens-tests-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    }

    var path: String { root.path(percentEncoded: false) }

    func dir(_ relative: String) throws -> URL {
        let u = root.appending(path: relative)
        try FileManager.default.createDirectory(at: u, withIntermediateDirectories: true)
        return u
    }

    /// Writes `bytes` of zeros. Real bytes, so allocated size is real too.
    @discardableResult
    func file(_ relative: String, bytes: Int) throws -> URL {
        let u = root.appending(path: relative)
        try FileManager.default.createDirectory(
            at: u.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data(count: bytes).write(to: u)
        return u
    }

    /// Same size as `file(_:bytes:)` but different content, so duplicate detection
    /// has a same-size-different-content case to reject.
    @discardableResult
    func fileFilled(_ relative: String, bytes: Int, byte: UInt8) throws -> URL {
        let u = root.appending(path: relative)
        try FileManager.default.createDirectory(
            at: u.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data(repeating: byte, count: bytes).write(to: u)
        return u
    }

    @discardableResult
    func hardLink(from existing: URL, to relative: String) throws -> URL {
        let u = root.appending(path: relative)
        // linkItem does not create intermediate directories, and when the parent
        // is missing it reports a misleading "source doesn't exist" error.
        try FileManager.default.createDirectory(
            at: u.deletingLastPathComponent(), withIntermediateDirectories: true)
        try FileManager.default.linkItem(at: existing, to: u)
        return u
    }

    @discardableResult
    func symlink(at relative: String, to target: String) throws -> URL {
        let u = root.appending(path: relative)
        try FileManager.default.createSymbolicLink(atPath: u.path(percentEncoded: false),
                                                  withDestinationPath: target)
        return u
    }

    /// Backdates an item's modification time.
    ///
    /// Staleness tests need a tree that looks weeks old without waiting weeks.
    /// Apply it *after* writing everything underneath — creating an entry inside a
    /// directory moves that directory's mtime back to now.
    func backdate(_ relative: String, days: Int) throws {
        let url = root.appending(path: relative)
        let when = Date().addingTimeInterval(-Double(days) * 86_400)
        try FileManager.default.setAttributes([.modificationDate: when],
                                              ofItemAtPath: url.path(percentEncoded: false))
    }

    func destroy() {
        assertInsideTemp()
        try? FileManager.default.removeItem(at: root)
    }

    private func assertInsideTemp() {
        let temp = FileManager.default.temporaryDirectory
            .resolvingSymlinksInPath().path(percentEncoded: false)
        let mine = root.resolvingSymlinksInPath().path(percentEncoded: false)
        precondition(mine.hasPrefix(temp) && mine != temp,
                     "refusing to delete \(mine): fixture root escaped the temp directory")
    }

    /// `du -sk <path>` in bytes, for comparing against the engine.
    static func duBytes(_ path: String) -> Int64? {
        let p = Process()
        p.executableURL = URL(filePath: "/usr/bin/du")
        p.arguments = ["-sk", path]
        let out = Pipe()
        p.standardOutput = out
        p.standardError = Pipe()
        do { try p.run() } catch { return nil }
        let data = out.fileHandleForReading.readDataToEndOfFile()
        p.waitUntilExit()
        guard let text = String(data: data, encoding: .utf8),
              let kb = Int64(text.split(separator: "\t").first?
                  .trimmingCharacters(in: .whitespaces) ?? "")
        else { return nil }
        return kb * 1024
    }
}

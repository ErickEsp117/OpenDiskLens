import Darwin
import Foundation

/// A mounted filesystem, as reported by `getmntinfo(3)`.
public struct MountInfo: Sendable, Identifiable, Hashable {
    public var id: String { mountPoint }
    public let mountPoint: String
    public let device: String
    public let fsType: String
    public let totalBytes: Int64
    public let freeBytes: Int64
    /// Blocks in use on *this* volume. See the note on `usedBytes` in
    /// `VolumeBreakdown` for why this is not `total - free` on APFS.
    public let usedBytes: Int64
    public let isReadOnly: Bool
    public let isBrowsable: Bool
    public let isAutomounted: Bool
    /// The name Finder shows, e.g. "Macintosh HD" or "My USB Drive".
    ///
    /// Neither of the other two identifiers is presentable: `device` is a node
    /// like `/dev/disk3s1` and `mountPoint` is a path. Never derived from the
    /// mount point when the volume itself can be asked — the startup disk is
    /// mounted at `/` and is not necessarily called "Macintosh HD".
    public let displayName: String
    /// Physically inside the Mac, as opposed to a USB / Thunderbolt / SD device.
    public let isInternal: Bool
    /// Can be unmounted and unplugged.
    public let isEjectable: Bool

    /// Whether a whole-disk scan should stay out by default.
    ///
    /// Network and automounted filesystems are excluded because probing them can
    /// block for many seconds each — `/System/Volumes/Data/home` is an autofs
    /// trigger on every Mac. Non-browsable volumes are excluded because they are
    /// usually a second copy of the system (this machine has one at
    /// `/Volumes/Data`), and walking it would count the same bytes twice.
    public var isSkippableByDefault: Bool {
        Self.isSkippable(fsType: fsType, isAutomounted: isAutomounted, isBrowsable: isBrowsable)
    }

    /// Split out from `isSkippableByDefault` so `mounts()` can apply the same rule
    /// *before* it has a value to ask — it decides there whether probing a volume
    /// for its name is safe. One rule, one place, so the two cannot drift apart.
    static func isSkippable(fsType: String, isAutomounted: Bool, isBrowsable: Bool) -> Bool {
        if ["nfs", "smbfs", "webdav", "afpfs", "ftp", "autofs", "devfs"].contains(fsType) {
            return true
        }
        return isAutomounted || !isBrowsable
    }
}

/// One named row in "where did the space go".
public struct SpaceRow: Sendable, Identifiable, Hashable {
    public var id: String { title }
    public let title: String
    public let bytes: Int64
    /// Shown to explain a row the user cannot act on.
    public let note: String?

    public init(title: String, bytes: Int64, note: String? = nil) {
        self.title = title
        self.bytes = bytes
        self.note = note
    }
}

/// A volume's space, split into rows that add up to what is actually used.
public struct VolumeBreakdown: Sendable {
    public let mountPoint: String
    public let totalBytes: Int64
    public let freeBytes: Int64
    /// Used bytes for this volume specifically.
    public let usedBytes: Int64
    /// Named rows summing to `usedBytes`, including an explicit remainder.
    public let rows: [SpaceRow]
}

/// Enumerates mounts and reconciles a scan against what the filesystem reports.
///
/// This module exists because summing files never equals what "About This Mac"
/// says, and a tool that hides the gap is quietly lying. Snapshots, purgeable
/// space, sibling volumes in the same APFS container and folders we were denied
/// all live in that gap, so each gets a row with a name.
public struct VolumeAccounting: Sendable {

    public init() {}

    /// Every mounted filesystem. Blocking but fast: one syscall.
    public func mounts() -> [MountInfo] {
        // MNT_NOWAIT: never block waiting for a stale network mount to answer.
        var count = getfsstat(nil, 0, MNT_NOWAIT)
        guard count > 0 else { return [] }

        // Raw allocation rather than `[statfs](repeating: statfs(), …)`: in Darwin
        // `statfs` is both a struct and the statfs(2) function, so writing
        // `statfs()` resolves to the function's overload set, not to an empty value.
        let buffer = UnsafeMutablePointer<statfs>.allocate(capacity: Int(count))
        defer { buffer.deallocate() }

        let size = Int32(MemoryLayout<statfs>.stride) * count
        count = getfsstat(buffer, size, MNT_NOWAIT)
        guard count > 0 else { return [] }

        return (0..<Int(count)).map { index in
            var fs = buffer[index]
            let blockSize = Int64(fs.f_bsize)
            let mountPoint = Self.string(&fs.f_mntonname)
            let fsType = Self.string(&fs.f_fstypename)
            let isBrowsable = fs.f_flags & UInt32(MNT_DONTBROWSE) == 0
            let isAutomounted = fs.f_flags & UInt32(MNT_AUTOMOUNTED) != 0

            // Presentation details come from `URLResourceValues`, which has no
            // MNT_NOWAIT equivalent: on a stale network mount or an autofs trigger
            // it blocks for seconds, which is the exact failure the flag above
            // exists to avoid. Those are precisely the mounts `isSkippable`
            // rejects, so the probe is gated on it and anything skipped keeps a
            // name derived from its path instead.
            let describable = !MountInfo.isSkippable(
                fsType: fsType, isAutomounted: isAutomounted, isBrowsable: isBrowsable)
            let described = describable ? Self.describe(mountPoint) : nil

            return MountInfo(
                mountPoint: mountPoint,
                device: Self.string(&fs.f_mntfromname),
                fsType: fsType,
                totalBytes: Int64(fs.f_blocks) * blockSize,
                freeBytes: Int64(fs.f_bavail) * blockSize,
                usedBytes: Int64(fs.f_blocks - fs.f_bfree) * blockSize,
                isReadOnly: fs.f_flags & UInt32(MNT_RDONLY) != 0,
                isBrowsable: isBrowsable,
                isAutomounted: isAutomounted,
                displayName: described?.name ?? Self.fallbackName(mountPoint),
                isInternal: described?.isInternal ?? true,
                isEjectable: described?.isEjectable ?? false)
        }
    }

    /// Asks a volume how it wants to be described. Blocking — see the call site
    /// for why this is not run on every mount.
    private static func describe(
        _ mountPoint: String
    ) -> (name: String, isInternal: Bool, isEjectable: Bool)? {
        guard let values = try? URL(filePath: mountPoint).resourceValues(forKeys: [
            .volumeNameKey, .volumeIsInternalKey, .volumeIsEjectableKey,
        ]), let name = values.volumeName, !name.isEmpty else { return nil }
        // Unknown defaults to internal and non-ejectable: claiming a volume is
        // removable when we could not tell invites the user to unplug it.
        return (name, values.volumeIsInternal ?? true, values.volumeIsEjectable ?? false)
    }

    /// Names a volume we were not willing to ask. "Startup Disk" rather than a
    /// guess like "Macintosh HD", which is only the default and is wrong on any
    /// Mac booted from a renamed or external volume.
    static func fallbackName(_ mountPoint: String) -> String {
        mountPoint == "/" ? "Startup Disk" : (mountPoint as NSString).lastPathComponent
    }

    /// The mount that contains `path`, i.e. the longest matching mount point.
    public func mount(containing path: String) -> MountInfo? {
        let target = Trasher.canonicalPath(path)
        return mounts()
            .filter { target == $0.mountPoint || target.hasPrefix($0.mountPoint == "/" ? "/" : $0.mountPoint + "/") }
            .max { $0.mountPoint.count < $1.mountPoint.count }
    }

    /// Splits the scanned volume's used space into named rows.
    ///
    /// Per-volume `used` comes from `statfs` on that volume — `(f_blocks -
    /// f_bfree) * f_bsize` — and never from `total - free`. On APFS the capacity
    /// figures are *container*-wide: verified on this machine, `df` reports the
    /// same 954 Gi size and the same free space for `/`, `/System/Volumes/Data`,
    /// `/System/Volumes/VM` and `/System/Volumes/Preboot` alike, because they
    /// share one container. Subtracting one from the other per volume is
    /// meaningless.
    public func breakdown(for result: ScanResult) -> VolumeBreakdown? {
        guard let mount = mount(containing: result.rootPath) else { return nil }

        var rows: [SpaceRow] = []
        let walked = result.totalOnDisk
        let scannedWholeVolume = Trasher.canonicalPath(result.rootPath) == mount.mountPoint

        rows.append(SpaceRow(
            title: scannedWholeVolume ? "Files OpenDiskLens measured" : "Files in the scanned folder",
            bytes: walked))

        if !result.deniedPaths.isEmpty {
            // Size genuinely unknown: we could not read these at all. Reported as a
            // count with a zero size rather than a guess, because inventing a
            // number here is exactly the dishonesty this breakdown exists to avoid.
            rows.append(SpaceRow(
                title: "Unreadable without Full Disk Access",
                bytes: 0,
                note: "\(result.deniedPaths.count) folders could not be opened, so their "
                    + "contents are missing from every total above."))
        }

        if let snapshots = Self.localSnapshotCount(mount.mountPoint), snapshots > 0 {
            rows.append(SpaceRow(
                title: "Time Machine local snapshots",
                bytes: 0,
                note: "\(snapshots) snapshot\(snapshots == 1 ? "" : "s") on this volume. "
                    + "macOS reclaims these automatically when space runs low; their size "
                    + "is not attributable to any file."))
        }

        if let purgeable = Self.purgeableBytes(mount.mountPoint), purgeable > 0 {
            rows.append(SpaceRow(
                title: "Purgeable",
                bytes: purgeable,
                note: "Caches and snapshots macOS will free on demand. Finder counts this "
                    + "as available even though it is currently occupied."))
        }

        if scannedWholeVolume {
            let remainder = mount.usedBytes - walked
            if remainder > 0 {
                rows.append(SpaceRow(
                    title: "Not attributable to files",
                    bytes: remainder,
                    note: "Other volumes sharing this APFS container, snapshot data, "
                        + "filesystem metadata, and anything the scan could not read."))
            }
        }

        return VolumeBreakdown(
            mountPoint: mount.mountPoint,
            totalBytes: mount.totalBytes,
            freeBytes: mount.freeBytes,
            usedBytes: mount.usedBytes,
            rows: rows)
    }

    // MARK: - Extras

    /// Purgeable space: what the volume reports as available for *important* use
    /// beyond what is actually free.
    ///
    /// `volumeAvailableCapacityForImportantUsage` includes space macOS would free
    /// by evicting caches and snapshots, so the difference from actually-free space is
    /// the purgeable amount.
    static func purgeableBytes(_ mountPoint: String) -> Int64? {
        let url = URL(filePath: mountPoint)
        guard let values = try? url.resourceValues(forKeys: [
            .volumeAvailableCapacityForImportantUsageKey,
            .volumeAvailableCapacityKey,
        ]),
            let important = values.volumeAvailableCapacityForImportantUsage,
            let plain = values.volumeAvailableCapacity
        else { return nil }
        let difference = Int64(important) - Int64(plain)
        return difference > 0 ? difference : 0
    }

    /// How many APFS local snapshots exist on a volume.
    ///
    /// Read-only: `tmutil listlocalsnapshots` only lists. Snapshot *sizes* are not
    /// exposed by any public API, so only the count is reported — better than a
    /// fabricated number.
    static func localSnapshotCount(_ mountPoint: String) -> Int? {
        let process = Process()
        process.executableURL = URL(filePath: "/usr/bin/tmutil")
        process.arguments = ["listlocalsnapshots", mountPoint]
        let out = Pipe()
        process.standardOutput = out
        process.standardError = Pipe()
        do { try process.run() } catch { return nil }
        let data = out.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        guard process.terminationStatus == 0,
              let text = String(data: data, encoding: .utf8) else { return nil }
        return text.split(separator: "\n")
            .filter { $0.contains("com.apple.TimeMachine") }.count
    }

    /// Reads a fixed-size C char array out of `statfs`.
    private static func string<T>(_ field: inout T) -> String {
        withUnsafePointer(to: &field) {
            $0.withMemoryRebound(to: CChar.self, capacity: MemoryLayout<T>.size) {
                String(cString: $0)
            }
        }
    }
}

/// One item staged for deletion.
public struct RemovalItem: Sendable, Hashable {
    /// Canonical path (see `Trasher.canonicalPath`) — the queue's identity key.
    public let path: String
    /// Bytes the caller expects to reclaim.
    ///
    /// Supplied, never recomputed. The scan already measured this
    /// (`NodeArena.onDisk`); re-`stat`ing a 200 000-file folder to learn what we
    /// measured a second ago would stall the confirmation sheet for no new truth.
    public let onDisk: Int64
    /// Removing this needs rights the app does not have — a root-owned support
    /// folder, another account's file. The UI must say so before the sheet.
    public let requiresAdmin: Bool
    /// The volume holding it cannot accept a move to the Trash
    /// (`Trasher.trashCapability`), so this item needs a different confirmation.
    public let trashUnsupported: Bool

    /// Canonicalizes `path` on the way in — one `realpath` per item, after which
    /// every comparison the queue makes is pure string work on resolved paths.
    public init(path: String, onDisk: Int64,
                requiresAdmin: Bool = false, trashUnsupported: Bool = false) {
        self.path = Trasher.canonicalPath(path)
        self.onDisk = onDisk
        self.requiresAdmin = requiresAdmin
        self.trashUnsupported = trashUnsupported
    }
}

/// The basket the UI fills before it asks for confirmation.
///
/// A value type on purpose: the confirmation sheet holds a snapshot that cannot
/// change under it while the user reads the total it is about to agree to.
public struct RemovalQueue: Sendable {
    /// What `add` did, and why it did not do more.
    public enum AddResult: Sendable, Equatable {
        case added
        /// The same canonical path is already queued — two spellings of one file.
        case duplicate
        /// A folder already queued contains this item, so its bytes are already
        /// in the total. Carries that folder's path.
        case coveredBy(String)
        /// This item is a folder containing things already queued. Carries them.
        case contains([String])
    }

    public private(set) var items: [RemovalItem] = []

    public init() {}

    public var count: Int { items.count }

    /// Sum of what the caller said each item occupies.
    ///
    /// Trustworthy only because overlap is impossible by construction — that is
    /// the whole reason `add` rejects nested items.
    public var reclaimableBytes: Int64 { items.reduce(0) { $0 + $1.onDisk } }

    /// Something here cannot be removed with the rights the app has.
    public var requiresAdmin: Bool { items.contains(where: \.requiresAdmin) }

    /// Something here lives on a volume with no Trash, so the batch cannot be
    /// fully reversible and the confirmation must be worded differently.
    public var hasTrashlessVolume: Bool { items.contains(where: \.trashUnsupported) }

    /// Canonical paths, in the order they were staged — ready for `Trasher.trash`.
    public var paths: [String] { items.map(\.path) }

    /// Stages `item`, unless it overlaps something already staged.
    ///
    /// Nesting is rejected rather than merged, because both consequences hurt:
    /// queueing a folder *and* a file inside it counts those bytes twice, so
    /// "you will reclaim 4.2 GB" becomes a lie; and after the move the
    /// transaction holds two records claiming the same file, at most one of which
    /// can be put back. Rejecting is also reversible from the UI's side — it
    /// still has the item and can tell the user why.
    @discardableResult
    public mutating func add(_ item: RemovalItem) -> AddResult {
        if items.contains(where: { $0.path == item.path }) { return .duplicate }
        if let container = items.first(where: { Self.path(item.path, isInside: $0.path) }) {
            return .coveredBy(container.path)
        }
        let contained = items.filter { Self.path($0.path, isInside: item.path) }
        if !contained.isEmpty { return .contains(contained.map(\.path)) }
        items.append(item)
        return .added
    }

    /// Unstages `path`, canonicalizing first so the UI may pass back whatever
    /// spelling it happens to hold.
    @discardableResult
    public mutating func remove(path: String) -> Bool {
        let target = Trasher.canonicalPath(path)
        guard let index = items.firstIndex(where: { $0.path == target }) else { return false }
        items.remove(at: index)
        return true
    }

    public mutating func removeAll() { items.removeAll() }

    public func contains(path: String) -> Bool {
        let target = Trasher.canonicalPath(path)
        return items.contains { $0.path == target }
    }

    /// True when `path` is strictly beneath `container`, compared one whole
    /// component at a time.
    ///
    /// `hasPrefix` alone would call `~/Downloads2` a child of `~/Downloads` and
    /// silently refuse to queue it.
    static func path(_ path: String, isInside container: String) -> Bool {
        guard path != container else { return false }
        let prefix = container.hasSuffix("/") ? container : container + "/"
        return path.hasPrefix(prefix)
    }
}

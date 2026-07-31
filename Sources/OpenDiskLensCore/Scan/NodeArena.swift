import Foundation

/// The scanned tree, stored as a struct of arrays rather than a graph of objects.
///
/// A class-per-node tree with a `String` name, `Date` fields and a child array
/// runs 250–400 bytes per node; at 5M files that is well over a gigabyte, which
/// would break the one promise this app makes about itself ("ligera"). Here each
/// node is a set of parallel array slots (~45 bytes), children of a directory
/// are stored contiguously, and a node is addressed by a plain `Int32` index.
///
/// Children are contiguous because a directory's entries are all appended in one
/// batch before any of them is descended into — so `firstChild ..< firstChild +
/// childCount` is exactly its children.
public struct NodeArena: Sendable {
    public private(set) var names = StringTable()

    var parent: [Int32] = []
    var nameID: [UInt32] = []
    var firstChild: [Int32] = []
    var childCount: [Int32] = []
    var objType: [UInt8] = []
    var flags: [UInt32] = []
    var modTime: [Int32] = []
    var accTime: [Int32] = []

    /// Size of this node alone (0 for directories).
    var selfOnDisk: [Int64] = []
    var selfLogical: [Int64] = []
    /// Size of this node plus everything beneath it. Filled in by aggregation.
    var subtreeOnDisk: [Int64] = []
    var subtreeLogical: [Int64] = []
    /// Number of files at or beneath this node.
    var subtreeFiles: [Int32] = []

    public init() {}

    public var count: Int { parent.count }

    /// Approximate resident cost per node, for the memory budget in the README.
    public var bytesPerNode: Int {
        guard count > 0 else { return 0 }
        let fixed = 4 + 4 + 4 + 4 + 1 + 4 + 4 + 4 + 8 + 8 + 8 + 8 + 4
        return fixed + names.byteCount / count
    }

    mutating func reserve(_ n: Int) {
        parent.reserveCapacity(n); nameID.reserveCapacity(n)
        firstChild.reserveCapacity(n); childCount.reserveCapacity(n)
        objType.reserveCapacity(n); flags.reserveCapacity(n)
        modTime.reserveCapacity(n); accTime.reserveCapacity(n)
        selfOnDisk.reserveCapacity(n); selfLogical.reserveCapacity(n)
        subtreeOnDisk.reserveCapacity(n); subtreeLogical.reserveCapacity(n)
        subtreeFiles.reserveCapacity(n)
        names.reserve(nodes: n)
    }

    @discardableResult
    mutating func append(
        parent p: Int32, name: String, objType t: ObjType, flags f: UInt32,
        modTime mt: Int32, accTime at: Int32, onDisk: Int64, logical: Int64
    ) -> Int32 {
        let idx = Int32(parent.count)
        parent.append(p)
        nameID.append(names.intern(name))
        firstChild.append(-1)
        childCount.append(0)
        objType.append(t.rawValue)
        flags.append(f)
        modTime.append(mt)
        accTime.append(at)
        selfOnDisk.append(onDisk)
        selfLogical.append(logical)
        subtreeOnDisk.append(onDisk)
        subtreeLogical.append(logical)
        // Directories are containers, and a symlink is a pointer rather than a
        // thing that occupies space — neither counts toward "N files".
        subtreeFiles.append((t == .directory || t == .symlink) ? 0 : 1)
        return idx
    }

    /// Records a size on the root when the scan target turns out to be a file.
    ///
    /// Pointing the scanner at a file is a reasonable thing to do, and answering
    /// "0 bytes" would be simply wrong.
    mutating func setRootFileSize(onDisk: Int64, logical: Int64) {
        guard count > 0 else { return }
        objType[0] = ObjType.regular.rawValue
        selfOnDisk[0] = onDisk
        selfLogical[0] = logical
        subtreeOnDisk[0] = onDisk
        subtreeLogical[0] = logical
        subtreeFiles[0] = 1
    }

    mutating func setChildren(of node: Int32, first: Int32, count n: Int32) {
        firstChild[Int(node)] = first
        childCount[Int(node)] = n
    }

    // MARK: - Read access

    public func name(_ i: Int32) -> String { names.string(nameID[Int(i)]) }
    public func isDirectory(_ i: Int32) -> Bool { objType[Int(i)] == ObjType.directory.rawValue }
    public func onDisk(_ i: Int32) -> Int64 { subtreeOnDisk[Int(i)] }
    public func logical(_ i: Int32) -> Int64 { subtreeLogical[Int(i)] }
    public func fileCount(_ i: Int32) -> Int32 { subtreeFiles[Int(i)] }
    /// Unix seconds of last access, or 0 when the filesystem reported none.
    ///
    /// A hint only: Spotlight indexing and backups touch atime without a human
    /// opening anything.
    public func accessTime(_ i: Int32) -> Int32 { accTime[Int(i)] }
    /// Unix seconds of last modification, or 0 when unreported.
    public func modifiedTime(_ i: Int32) -> Int32 { modTime[Int(i)] }
    /// Raw `st_flags`, so callers can test SF_DATALESS / SF_RESTRICTED without a
    /// second `stat` per file.
    public func fileFlags(_ i: Int32) -> UInt32 { flags[Int(i)] }
    /// Index of the parent, or -1 for the root.
    public func parentIndex(_ i: Int32) -> Int32 { parent[Int(i)] }
    public func children(_ i: Int32) -> Range<Int32> {
        let f = firstChild[Int(i)], c = childCount[Int(i)]
        guard f >= 0, c > 0 else { return 0..<0 }
        return f..<(f + c)
    }

    /// Rebuilds the absolute path by walking parents. Deliberately not stored.
    public func path(_ i: Int32, root: String) -> String {
        var parts: [String] = []
        var cur = i
        while cur > 0 {
            parts.append(name(cur))
            cur = parent[Int(cur)]
        }
        var url = URL(filePath: root)
        for part in parts.reversed() { url.append(path: part) }
        return url.path(percentEncoded: false)
    }

    /// Splices a subtree scanned on another thread in under `parentNode`.
    ///
    /// `other`'s node 0 *is* `parentNode` — the worker rescanned that directory
    /// as its own root — so its children become `parentNode`'s children and
    /// every index shifts by the same offset. Parent-before-child order is
    /// preserved, which is what lets `aggregate()` stay a single reverse pass.
    mutating func graft(_ other: NodeArena, under parentNode: Int32) {
        guard other.count > 1 else { return }
        let nameOffset = names.merge(other.names)
        let base = Int32(count)          // where other's node 1 lands
        let shift = base - 1             // other index i>0 -> i + shift

        func remap(_ i: Int32) -> Int32 {
            i <= 0 ? parentNode : i + shift
        }

        for i in 1..<other.count {
            parent.append(remap(other.parent[i]))
            nameID.append(other.nameID[i] + nameOffset)
            let fc = other.firstChild[i]
            firstChild.append(fc >= 1 ? fc + shift : -1)
            childCount.append(other.childCount[i])
            objType.append(other.objType[i])
            flags.append(other.flags[i])
            modTime.append(other.modTime[i])
            accTime.append(other.accTime[i])
            selfOnDisk.append(other.selfOnDisk[i])
            selfLogical.append(other.selfLogical[i])
            // Re-derive subtree sums from scratch in aggregate(); seeding them
            // with the worker's already-aggregated values would double-count.
            subtreeOnDisk.append(other.selfOnDisk[i])
            subtreeLogical.append(other.selfLogical[i])
            subtreeFiles.append(
                (other.objType[i] == ObjType.directory.rawValue
                 || other.objType[i] == ObjType.symlink.rawValue) ? 0 : 1)
        }

        let rootFirst = other.firstChild[0]
        firstChild[Int(parentNode)] = rootFirst >= 1 ? rootFirst + shift : -1
        childCount[Int(parentNode)] = other.childCount[0]
    }

    /// Sums sizes from the leaves up.
    ///
    /// Nodes are appended parent-before-child, so a single reverse pass over the
    /// arrays aggregates the whole tree — no recursion, no stack depth limit on
    /// pathological directory nesting.
    mutating func aggregate() {
        guard count > 1 else { return }
        for i in stride(from: count - 1, through: 1, by: -1) {
            let p = Int(parent[i])
            guard p >= 0 else { continue }
            subtreeOnDisk[p] += subtreeOnDisk[i]
            subtreeLogical[p] += subtreeLogical[i]
            subtreeFiles[p] += subtreeFiles[i]
        }
    }
}

import Foundation

/// Names for every node, packed into one contiguous byte buffer.
///
/// A `String` per node would cost an allocation and ~32 bytes of object header
/// each; at 5M files that is the difference between a scan you can hold in
/// memory and one you cannot. Nodes store a `UInt32` id instead, and full paths
/// are reconstructed on demand by walking parents.
public struct StringTable: Sendable {
    private var bytes: [UInt8] = []
    private var offsets: [UInt32] = []   // offsets[id] ..< offsets[id+1]

    public init() {
        offsets.append(0)
        bytes.reserveCapacity(1 << 20)
        offsets.reserveCapacity(1 << 16)
    }

    public var count: Int { offsets.count - 1 }
    public var byteCount: Int { bytes.count }

    public mutating func intern(_ s: String) -> UInt32 {
        let id = UInt32(offsets.count - 1)
        bytes.append(contentsOf: s.utf8)
        offsets.append(UInt32(bytes.count))
        return id
    }

    public func string(_ id: UInt32) -> String {
        let i = Int(id)
        guard i >= 0, i + 1 < offsets.count else { return "" }
        let lo = Int(offsets[i]), hi = Int(offsets[i + 1])
        guard lo <= hi, hi <= bytes.count else { return "" }
        return String(decoding: bytes[lo..<hi], as: UTF8.self)
    }

    /// Appends every name from `other` and returns the id offset to add to
    /// `other`'s ids so they resolve correctly here. Used when grafting a
    /// subtree scanned on another thread.
    mutating func merge(_ other: StringTable) -> UInt32 {
        let offset = UInt32(offsets.count - 1)
        let base = UInt32(bytes.count)
        bytes.append(contentsOf: other.bytes)
        // other.offsets[0] is always 0, so skip it and rebase the rest.
        for i in 1..<other.offsets.count {
            offsets.append(base + other.offsets[i])
        }
        return offset
    }

    mutating func reserve(nodes: Int, avgNameBytes: Int = 16) {
        offsets.reserveCapacity(nodes + 1)
        bytes.reserveCapacity(nodes * avgNameBytes)
    }
}

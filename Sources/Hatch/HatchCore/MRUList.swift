import Foundation

/// Most-recently-used ordering of keys (e.g. window IDs). Newest first.
public struct MRUList<Key: Hashable>: Sendable where Key: Sendable {
    private var stamps: [Key: UInt64] = [:]
    private var clock: UInt64 = 0

    public init() {}

    public mutating func touch(_ key: Key) {
        clock += 1
        stamps[key] = clock
    }

    public mutating func remove(_ key: Key) { stamps[key] = nil }

    public func rank(_ key: Key) -> UInt64 { stamps[key] ?? 0 }

    /// Stable sort: keys touched more recently come first; untouched keys keep relative order.
    public func sorted<T>(_ items: [T], key: (T) -> Key) -> [T] {
        items.enumerated().sorted { lhs, rhs in
            let l = rank(key(lhs.element)), r = rank(key(rhs.element))
            if l != r { return l > r }
            return lhs.offset < rhs.offset
        }.map(\.element)
    }
}

import Foundation

/// One downloaded file, as the cache planner sees it.
public struct CacheEntry: Hashable, Sendable {
    public var id: String
    public var size: Int64
    public var lastUsed: Date?
    public var pinned: Bool

    public init(id: String, size: Int64, lastUsed: Date?, pinned: Bool) {
        self.id = id
        self.size = size
        self.lastUsed = lastUsed
        self.pinned = pinned
    }
}

/// Decides which downloaded files to remove so the cache stays under its limit.
public enum CachePlanner {
    /// Least recently used unpinned files first, until the total is at or below `limit`.
    /// Pinned files are never chosen, even when they alone exceed the limit.
    /// `protected` lists files in use right now (open, uploading), which are skipped.
    public static func evictionPlan(entries: [CacheEntry], limit: Int64, protected: Set<String> = []) -> [CacheEntry] {
        var total = entries.reduce(Int64(0)) { $0 + $1.size }
        guard total > limit else { return [] }
        let candidates = entries
            .filter { !$0.pinned && !protected.contains($0.id) }
            .sorted { a, b in
                let ta = a.lastUsed ?? .distantPast
                let tb = b.lastUsed ?? .distantPast
                if ta != tb { return ta < tb }
                return a.size > b.size
            }
        var plan: [CacheEntry] = []
        for entry in candidates {
            guard total > limit else { break }
            plan.append(entry)
            total -= entry.size
        }
        return plan
    }
}

import Foundation

/// What Mountwell last saw of one item, plus its local state.
public struct ItemRecord: Hashable, Sendable {
    /// Stable identifier. Survives renames and moves made through Mountwell, and renames on the server
    /// when the server keeps a file ID or the same version tag.
    public var id: String
    public var parentID: String?
    public var path: RemotePath
    public var isDirectory: Bool
    public var size: Int64
    public var modified: Date?
    public var etag: String?
    public var serverID: String?
    public var contentToken: String
    /// Bumps on every rename, move or metadata change.
    public var metadataSeq: Int64
    public var pinned: Bool
    public var materialized: Bool
    public var lastUsed: Date?
    /// Folders: when their children were last listed successfully.
    public var listedAt: Date?
    /// When Mountwell itself last wrote this item to the server. A listing that started earlier is
    /// stale for this item and never removes or overwrites it.
    public var syncedAt: Date?

    public static let rootID = "root"

    public var name: String { path.isRoot ? "" : path.name }
    public var isRoot: Bool { id == ItemRecord.rootID }

    /// Version strings handed to the File Provider system.
    public var contentVersion: String { contentToken }
    public var metadataVersion: String { "\(metadataSeq):\(contentToken)" }

    public init(
        id: String, parentID: String?, path: RemotePath, isDirectory: Bool, size: Int64 = 0, modified: Date? = nil,
        etag: String? = nil, serverID: String? = nil, contentToken: String, metadataSeq: Int64 = 0, pinned: Bool = false,
        materialized: Bool = false, lastUsed: Date? = nil, listedAt: Date? = nil, syncedAt: Date? = nil
    ) {
        self.id = id
        self.parentID = parentID
        self.path = path
        self.isDirectory = isDirectory
        self.size = size
        self.modified = modified
        self.etag = etag
        self.serverID = serverID
        self.contentToken = contentToken
        self.metadataSeq = metadataSeq
        self.pinned = pinned
        self.materialized = materialized
        self.lastUsed = lastUsed
        self.listedAt = listedAt
        self.syncedAt = syncedAt
    }
}

/// The result of comparing a fresh folder listing with what was seen before.
public struct ListingDiff: Equatable, Sendable {
    public struct Rename: Equatable, Sendable {
        public var id: String
        public var entry: RemoteEntry
    }

    public var added: [RemoteEntry] = []
    /// Same name, content or details changed.
    public var updated: [(id: String, entry: RemoteEntry)] = []
    /// Disappeared under one name and appeared under another with the same server ID or version tag.
    public var renamed: [Rename] = []
    public var removed: [String] = []

    public var isEmpty: Bool { added.isEmpty && updated.isEmpty && renamed.isEmpty && removed.isEmpty }

    public static func == (lhs: ListingDiff, rhs: ListingDiff) -> Bool {
        lhs.added == rhs.added && lhs.renamed == rhs.renamed && lhs.removed == rhs.removed
            && lhs.updated.map(\.id) == rhs.updated.map(\.id) && lhs.updated.map(\.entry) == rhs.updated.map(\.entry)
    }

    /// Compares `entries` (a successful listing of one folder) with `existing` (that folder's known children).
    ///
    /// - `protectedAfter`: records Mountwell wrote after the listing started are newer than the listing, so
    ///   they're neither removed nor overwritten by it.
    public static func compute(existing: [ItemRecord], entries: [RemoteEntry], listingStartedAt: Date) -> ListingDiff {
        var diff = ListingDiff()
        var known: [String: ItemRecord] = [:]
        for record in existing { known[record.path.name] = record }
        var unmatchedAdds: [RemoteEntry] = []
        var seen = Set<String>()

        for entry in entries {
            seen.insert(entry.name)
            guard let record = known[entry.name] else {
                unmatchedAdds.append(entry)
                continue
            }
            if let synced = record.syncedAt, synced > listingStartedAt { continue }
            if record.isDirectory != entry.isDirectory {
                diff.removed.append(record.id)
                unmatchedAdds.append(entry)
                continue
            }
            if record.contentToken != entry.contentToken || record.size != entry.size
                || !sameSecond(record.modified, entry.modified) || (entry.serverID != nil && record.serverID != entry.serverID) {
                diff.updated.append((record.id, entry))
            }
        }

        var gone = existing.filter { !seen.contains($0.path.name) && !$0.isRoot }
        gone.removeAll { record in
            if let synced = record.syncedAt, synced > listingStartedAt { return true }
            return false
        }

        // Rename detection: same server file ID, or a file with the same non-empty version tag and size.
        for entry in unmatchedAdds {
            let index = gone.firstIndex { record in
                guard record.isDirectory == entry.isDirectory else { return false }
                if let a = record.serverID, let b = entry.serverID { return a == b }
                if !entry.isDirectory, let a = record.etag, let b = entry.etag, !a.isEmpty {
                    return a == b && record.size == entry.size
                }
                return false
            }
            if let index {
                diff.renamed.append(Rename(id: gone[index].id, entry: entry))
                gone.remove(at: index)
            } else {
                diff.added.append(entry)
            }
        }
        diff.removed.append(contentsOf: gone.map(\.id))
        return diff
    }

    private static func sameSecond(_ a: Date?, _ b: Date?) -> Bool {
        switch (a, b) {
        case (nil, nil): return true
        case let (a?, b?): return abs(a.timeIntervalSince1970 - b.timeIntervalSince1970) < 1
        default: return b == nil
        }
    }
}

import Foundation

/// The local record of everything Mountwell has seen on one connection, plus a change log the File
/// Provider system reads through sync anchors.
///
/// Thread-safe: every call is serialised on one connection.
public final class ItemDatabase: @unchecked Sendable {
    public static let schemaVersion = 1

    private let db: SQLiteConnection
    private let lock = NSRecursiveLock()
    /// Changes when the database is created from scratch; anchors from another epoch are expired.
    public let epoch: String

    public init(url: URL) throws {
        db = try SQLiteConnection(url: url)
        let version = db.userVersion
        if version > Self.schemaVersion {
            throw SQLiteError(code: -1, message: "Item database is from a newer Mountwell (version \(version))")
        }
        if version < 1 { try Self.migrateToV1(db) }
        if let stored = try db.prepare("SELECT value FROM meta WHERE key = 'epoch'").firstRow({ $0.text(0) }) {
            epoch = stored
        } else {
            let fresh = UUID().uuidString
            try db.prepare("INSERT INTO meta(key, value) VALUES ('epoch', ?)").run([.text(fresh)])
            epoch = fresh
        }
        try ensureRoot()
    }

    private static func migrateToV1(_ db: SQLiteConnection) throws {
        try db.transaction {
            try db.execute("""
            CREATE TABLE IF NOT EXISTS items (
                id TEXT PRIMARY KEY,
                parent_id TEXT,
                path TEXT NOT NULL UNIQUE,
                is_dir INTEGER NOT NULL,
                size INTEGER NOT NULL DEFAULT 0,
                mtime REAL,
                etag TEXT,
                server_id TEXT,
                content_token TEXT NOT NULL,
                meta_seq INTEGER NOT NULL DEFAULT 0,
                pinned INTEGER NOT NULL DEFAULT 0,
                materialized INTEGER NOT NULL DEFAULT 0,
                last_used REAL,
                listed_at REAL,
                synced_at REAL
            );
            CREATE INDEX IF NOT EXISTS items_parent ON items(parent_id, path);
            CREATE TABLE IF NOT EXISTS changes (
                seq INTEGER PRIMARY KEY AUTOINCREMENT,
                item_id TEXT NOT NULL,
                deleted INTEGER NOT NULL
            );
            CREATE INDEX IF NOT EXISTS changes_item ON changes(item_id);
            CREATE TABLE IF NOT EXISTS meta (key TEXT PRIMARY KEY, value TEXT);
            CREATE TABLE IF NOT EXISTS upload_sessions (
                path TEXT PRIMARY KEY,
                local_key TEXT NOT NULL,
                upload_id TEXT NOT NULL,
                parts TEXT NOT NULL,
                updated REAL NOT NULL
            );
            PRAGMA user_version = 1;
            """)
        }
    }

    private func ensureRoot() throws {
        try locked {
            let exists = try db.prepare("SELECT 1 FROM items WHERE id = ?").firstRow([.text(ItemRecord.rootID)]) { _ in true } ?? false
            if !exists {
                try db.prepare("INSERT INTO items(id, parent_id, path, is_dir, content_token) VALUES (?, NULL, '/', 1, 'dir')")
                    .run([.text(ItemRecord.rootID)])
            }
        }
    }

    private func locked<T>(_ body: () throws -> T) rethrows -> T {
        lock.lock()
        defer { lock.unlock() }
        return try body()
    }

    // MARK: - Reading

    private static let columns = "id, parent_id, path, is_dir, size, mtime, etag, server_id, content_token, meta_seq, pinned, materialized, last_used, listed_at, synced_at"

    private static func record(_ row: Row) -> ItemRecord {
        ItemRecord(
            id: row.text(0),
            parentID: row.optionalText(1),
            path: RemotePath(row.text(2)) ?? .root,
            isDirectory: row.bool(3),
            size: row.int64(4),
            modified: row.optionalDate(5),
            etag: row.optionalText(6),
            serverID: row.optionalText(7),
            contentToken: row.text(8),
            metadataSeq: row.int64(9),
            pinned: row.bool(10),
            materialized: row.bool(11),
            lastUsed: row.optionalDate(12),
            listedAt: row.optionalDate(13),
            syncedAt: row.optionalDate(14)
        )
    }

    public func record(id: String) throws -> ItemRecord? {
        try locked {
            try db.prepare("SELECT \(Self.columns) FROM items WHERE id = ?").firstRow([.text(id)], Self.record)
        }
    }

    public func record(path: RemotePath) throws -> ItemRecord? {
        try locked {
            try db.prepare("SELECT \(Self.columns) FROM items WHERE path = ?").firstRow([.text(path.string)], Self.record)
        }
    }

    /// Children of a folder, sorted by name, in pages. `after` is the last name of the previous page.
    public func children(of parentID: String, after: String? = nil, limit: Int = 1000) throws -> [ItemRecord] {
        try locked {
            guard let parent = try record(id: parentID) else { return [] }
            let afterPath = after.map { parent.path.appending($0).string } ?? ""
            return try db.prepare("SELECT \(Self.columns) FROM items WHERE parent_id = ? AND path > ? ORDER BY path LIMIT ?")
                .rows([.text(parentID), .text(afterPath), .int(Int64(limit))], Self.record)
        }
    }

    public func childCount(of parentID: String) throws -> Int {
        try locked {
            try db.prepare("SELECT COUNT(*) FROM items WHERE parent_id = ?").firstRow([.text(parentID)]) { $0.int(0) } ?? 0
        }
    }

    /// Whether the item or any folder above it is pinned ("Keep Downloaded").
    public func isEffectivelyPinned(id: String) throws -> Bool {
        try locked {
            var current = try record(id: id)
            while let item = current {
                if item.pinned { return true }
                guard let parent = item.parentID else { return false }
                current = try record(id: parent)
            }
            return false
        }
    }

    // MARK: - Applying what the server says

    /// Applies a successful listing of `directoryID`. Returns what changed.
    ///
    /// Only call this with a listing that succeeded: an error is not an empty folder.
    @discardableResult
    public func applyListing(directoryID: String, entries: [RemoteEntry], listingStartedAt: Date, now: Date = Date()) throws -> ListingDiff {
        try locked {
            try db.transaction {
                guard let directory = try record(id: directoryID), directory.isDirectory else {
                    return ListingDiff()
                }
                let existing = try db.prepare("SELECT \(Self.columns) FROM items WHERE parent_id = ?")
                    .rows([.text(directoryID)], Self.record)
                // Entries must be direct children of the directory.
                // A server can name the same item twice; the path column is unique, so keep the first.
                var seenPaths = Set<[UInt8]>()
                let valid = entries.filter {
                    $0.path.parent == directory.path && !$0.path.isRoot && seenPaths.insert(Array($0.path.name.utf8)).inserted
                }
                let diff = ListingDiff.compute(existing: existing, entries: valid, listingStartedAt: listingStartedAt)

                for id in diff.removed { try removeSubtree(id: id) }
                for rename in diff.renamed {
                    guard let old = try record(id: rename.id) else { continue }
                    try relocate(old, to: rename.entry.path, parentID: directoryID)
                    try update(id: rename.id, with: rename.entry, keepSynced: false)
                }
                for (id, entry) in diff.updated {
                    try update(id: id, with: entry, keepSynced: false)
                }
                for entry in diff.added {
                    try insert(entry, id: UUID().uuidString, parentID: directoryID, synced: nil)
                }
                try db.prepare("UPDATE items SET listed_at = ? WHERE id = ?").run([.double(now.timeIntervalSince1970), .text(directoryID)])
                return diff
            }
        }
    }

    /// Records an item Mountwell just wrote to the server (create, upload, rename). Returns the record.
    @discardableResult
    public func upsert(_ entry: RemoteEntry, id: String? = nil, now: Date = Date()) throws -> ItemRecord {
        try locked {
            try db.transaction {
                let parentPath = entry.path.parent
                guard let parent = try record(path: parentPath) else {
                    throw SQLiteError(code: -1, message: "Parent folder isn't known")
                }
                if let id, let existing = try record(id: id) {
                    if existing.path != entry.path {
                        // Something else may already sit at the destination path in our records; it's been replaced.
                        if let occupant = try record(path: entry.path), occupant.id != id { try removeSubtree(id: occupant.id) }
                        try relocate(existing, to: entry.path, parentID: parent.id)
                    }
                    try update(id: id, with: entry, keepSynced: true, now: now)
                } else if let occupant = try record(path: entry.path) {
                    if occupant.isDirectory != entry.isDirectory {
                        try removeSubtree(id: occupant.id)
                        try insert(entry, id: id ?? UUID().uuidString, parentID: parent.id, synced: now)
                    } else {
                        try update(id: occupant.id, with: entry, keepSynced: true, now: now)
                    }
                } else {
                    try insert(entry, id: id ?? UUID().uuidString, parentID: parent.id, synced: now)
                }
                guard let result = try record(path: entry.path) else {
                    throw SQLiteError(code: -1, message: "Upsert lost the record")
                }
                return result
            }
        }
    }

    /// Removes an item (and, for a folder, everything in it) after it was deleted on the server.
    public func remove(id: String) throws {
        try locked { try db.transaction { try removeSubtree(id: id) } }
    }

    /// Records that a folder and everything below were moved (rename or new parent).
    public func move(id: String, to newPath: RemotePath) throws {
        try locked {
            try db.transaction {
                guard let item = try record(id: id), let parent = try record(path: newPath.parent) else { return }
                try relocate(item, to: newPath, parentID: parent.id)
            }
        }
    }

    // MARK: - Local state

    public func setPinned(id: String, pinned: Bool) throws {
        try locked {
            try db.transaction {
                try db.prepare("UPDATE items SET pinned = ?, meta_seq = meta_seq + 1 WHERE id = ?").run([.int(pinned ? 1 : 0), .text(id)])
                try logChange(id: id, deleted: false)
                // Children inherit the policy; tell the system they changed too.
                if let item = try record(id: id), item.isDirectory {
                    let prefix = item.path.isRoot ? "/" : item.path.string + "/"
                    let ids = try db.prepare("SELECT id FROM items WHERE \(Self.insidePrefix)")
                        .rows(Self.prefixBounds(prefix)) { $0.text(0) }
                    for child in ids where child != id { try logChange(id: child, deleted: false) }
                }
            }
        }
    }

    public func touch(id: String, at date: Date) throws {
        try locked {
            try db.prepare("UPDATE items SET last_used = ? WHERE id = ?").run([.double(date.timeIntervalSince1970), .text(id)])
        }
    }

    public func setMaterialized(id: String, _ value: Bool) throws {
        try locked {
            try db.prepare("UPDATE items SET materialized = ? WHERE id = ?").run([.int(value ? 1 : 0), .text(id)])
        }
    }

    /// Replaces the set of materialized (downloaded) items.
    public func replaceMaterialized(with ids: Set<String>) throws {
        try locked {
            try db.transaction {
                try db.execute("UPDATE items SET materialized = 0 WHERE materialized = 1")
                let stmt = try db.prepare("UPDATE items SET materialized = 1 WHERE id = ?")
                for id in ids { try stmt.run([.text(id)]) }
            }
        }
    }

    /// Downloaded files with their size, last use and pin state, for eviction planning.
    public func materializedFiles() throws -> [CacheEntry] {
        try locked {
            let rows = try db.prepare("SELECT id, size, last_used FROM items WHERE materialized = 1 AND is_dir = 0")
                .rows { (id: $0.text(0), size: $0.int64(1), lastUsed: $0.optionalDate(2)) }
            return try rows.map { row in
                CacheEntry(id: row.id, size: row.size, lastUsed: row.lastUsed, pinned: try isEffectivelyPinned(id: row.id))
            }
        }
    }

    /// Total bytes of downloaded files.
    public func materializedBytes() throws -> Int64 {
        try locked {
            try db.prepare("SELECT COALESCE(SUM(size), 0) FROM items WHERE materialized = 1 AND is_dir = 0").firstRow { $0.int64(0) } ?? 0
        }
    }

    /// Total bytes of every file Mountwell has seen on the server (the size of the known tree).
    public func knownBytes() throws -> Int64 {
        try locked {
            try db.prepare("SELECT COALESCE(SUM(size), 0) FROM items WHERE is_dir = 0").firstRow { $0.int64(0) } ?? 0
        }
    }

    /// Folders listed recently, most recent first: the working set to refresh.
    public func recentlyListedFolders(since: Date, limit: Int) throws -> [ItemRecord] {
        try locked {
            try db.prepare("SELECT \(Self.columns) FROM items WHERE is_dir = 1 AND listed_at >= ? ORDER BY listed_at DESC LIMIT ?")
                .rows([.double(since.timeIntervalSince1970), .int(Int64(limit))], Self.record)
        }
    }

    // MARK: - Change log

    /// The newest change sequence number.
    public func currentSequence() throws -> Int64 {
        try locked {
            try db.prepare("SELECT COALESCE(MAX(seq), 0) FROM changes").firstRow { $0.int64(0) } ?? 0
        }
    }

    public struct ChangePage: Sendable {
        public var updated: [ItemRecord]
        public var deletedIDs: [String]
        public var lastSequence: Int64
        public var hasMore: Bool
    }

    /// Changes after `sequence`, oldest first.
    public func changes(after sequence: Int64, limit: Int = 500) throws -> ChangePage {
        try locked {
            let rows = try db.prepare("SELECT seq, item_id, deleted FROM changes WHERE seq > ? ORDER BY seq LIMIT ?")
                .rows([.int(sequence), .int(Int64(limit + 1))]) { (seq: $0.int64(0), id: $0.text(1), deleted: $0.bool(2)) }
            let page = rows.prefix(limit)
            var updated: [ItemRecord] = []
            var deleted: [String] = []
            for row in page {
                if row.deleted {
                    deleted.append(row.id)
                } else if let item = try record(id: row.id) {
                    updated.append(item)
                }
            }
            return ChangePage(updated: updated, deletedIDs: deleted, lastSequence: page.last?.seq ?? sequence, hasMore: rows.count > limit)
        }
    }

    // MARK: - Resumable uploads

    public struct UploadSession: Codable, Sendable, Equatable {
        public var uploadID: String
        public var localKey: String
        public var parts: [UploadPart]
        public init(uploadID: String, localKey: String, parts: [UploadPart]) {
            self.uploadID = uploadID
            self.localKey = localKey
            self.parts = parts
        }
    }

    public struct UploadPart: Codable, Sendable, Equatable {
        public var number: Int
        public var etag: String
        public init(number: Int, etag: String) {
            self.number = number
            self.etag = etag
        }
    }

    public func uploadSession(for path: RemotePath) throws -> UploadSession? {
        try locked {
            try db.prepare("SELECT upload_id, local_key, parts FROM upload_sessions WHERE path = ?").firstRow([.text(path.string)]) { row in
                let parts = (try? JSONDecoder().decode([UploadPart].self, from: Data(row.text(2).utf8))) ?? []
                return UploadSession(uploadID: row.text(0), localKey: row.text(1), parts: parts)
            }
        }
    }

    public func saveUploadSession(_ session: UploadSession, for path: RemotePath) throws {
        let parts = String(decoding: try JSONEncoder().encode(session.parts), as: UTF8.self)
        try locked {
            try db.prepare("INSERT OR REPLACE INTO upload_sessions(path, local_key, upload_id, parts, updated) VALUES (?, ?, ?, ?, ?)")
                .run([.text(path.string), .text(session.localKey), .text(session.uploadID), .text(parts), .double(Date().timeIntervalSince1970)])
        }
    }

    public func removeUploadSession(for path: RemotePath) throws {
        try locked { try db.prepare("DELETE FROM upload_sessions WHERE path = ?").run([.text(path.string)]) }
    }

    // MARK: - Internals (call with the lock held)

    /// Everything below a folder, as a byte range on the indexed `path` column. (Counting characters with `substr`
    /// missed names with combining accents, which Swift and SQLite count differently.)
    private static let insidePrefix = "path >= ? AND path < ?"

    /// `prefix` ends in `/`; `0` is the byte after `/`, so [prefix, upper) is exactly the paths that start with it.
    private static func prefixBounds(_ prefix: String) -> [SQLValue] {
        [.text(prefix), .text(String(prefix.dropLast()) + "0")]
    }

    private func insert(_ entry: RemoteEntry, id: String, parentID: String, synced: Date?) throws {
        try db.prepare("""
        INSERT INTO items(id, parent_id, path, is_dir, size, mtime, etag, server_id, content_token, meta_seq, synced_at)
        VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, 0, ?)
        """).run([
            .text(id), .text(parentID), .text(entry.path.string), .int(entry.isDirectory ? 1 : 0), .int(entry.size),
            entry.modified.sql, entry.etag.sql, entry.serverID.sql, .text(entry.contentToken), synced.sql,
        ])
        try logChange(id: id, deleted: false)
    }

    private func update(id: String, with entry: RemoteEntry, keepSynced: Bool, now: Date = Date()) throws {
        let synced: SQLValue = keepSynced ? .double(now.timeIntervalSince1970) : .null
        try db.prepare("""
        UPDATE items SET size = ?, mtime = ?, etag = ?, server_id = COALESCE(?, server_id), content_token = ?,
            meta_seq = meta_seq + 1, synced_at = COALESCE(?, synced_at) WHERE id = ?
        """).run([.int(entry.size), entry.modified.sql, entry.etag.sql, entry.serverID.sql, .text(entry.contentToken), synced, .text(id)])
        try logChange(id: id, deleted: false)
    }

    /// Moves a record and rewrites the paths of everything below it.
    private func relocate(_ item: ItemRecord, to newPath: RemotePath, parentID: String) throws {
        guard item.path != newPath else {
            if item.parentID != parentID {
                try db.prepare("UPDATE items SET parent_id = ?, meta_seq = meta_seq + 1 WHERE id = ?").run([.text(parentID), .text(item.id)])
                try logChange(id: item.id, deleted: false)
            }
            return
        }
        if item.isDirectory {
            let oldPrefix = item.path.string + "/"
            let descendants = try db.prepare("SELECT id, path FROM items WHERE \(Self.insidePrefix)")
                .rows(Self.prefixBounds(oldPrefix)) { (id: $0.text(0), path: $0.text(1)) }
            // Move descendants out of the way first so the UNIQUE(path) constraint holds mid-update.
            let stmt = try db.prepare("UPDATE items SET path = ? WHERE id = ?")
            for d in descendants { try stmt.run([.text("\u{1}moving/" + d.id), .text(d.id)]) }
            try db.prepare("UPDATE items SET path = ?, parent_id = ?, meta_seq = meta_seq + 1 WHERE id = ?")
                .run([.text(newPath.string), .text(parentID), .text(item.id)])
            for d in descendants {
                guard let old = RemotePath(d.path) else { continue }
                try stmt.run([.text(old.rebased(from: item.path, to: newPath).string), .text(d.id)])
            }
        } else {
            try db.prepare("UPDATE items SET path = ?, parent_id = ?, meta_seq = meta_seq + 1 WHERE id = ?")
                .run([.text(newPath.string), .text(parentID), .text(item.id)])
        }
        try logChange(id: item.id, deleted: false)
    }

    private func removeSubtree(id: String) throws {
        guard let item = try record(id: id), !item.isRoot else { return }
        var ids = [id]
        if item.isDirectory {
            let prefix = item.path.string + "/"
            ids += try db.prepare("SELECT id FROM items WHERE \(Self.insidePrefix)")
                .rows(Self.prefixBounds(prefix)) { $0.text(0) }
        }
        let delete = try db.prepare("DELETE FROM items WHERE id = ?")
        for removed in ids {
            try delete.run([.text(removed)])
            try logChange(id: removed, deleted: true)
        }
    }

    private func logChange(id: String, deleted: Bool) throws {
        // Keep one row per item: the newest change wins.
        try db.prepare("DELETE FROM changes WHERE item_id = ?").run([.text(id)])
        try db.prepare("INSERT INTO changes(item_id, deleted) VALUES (?, ?)").run([.text(id), .int(deleted ? 1 : 0)])
    }
}

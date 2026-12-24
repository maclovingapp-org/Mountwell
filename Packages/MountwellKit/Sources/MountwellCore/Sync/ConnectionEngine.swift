import Foundation

/// Errors the File Provider glue turns into system errors.
public enum EngineError: Error, Sendable, Equatable {
    case noSuchItem(String)
    /// Something with that name already exists where the item was going.
    case collision(existingID: String)
    /// The item changed on the server since this Mac last saw it; deleting it would lose those changes.
    case deletionRejected(ItemRecord)
    case directoryNotEmpty
    /// Kept out of sync on purpose (Finder metadata files).
    case excluded
    case remote(RemoteError)
    case local(String)
}

/// Everything one connection does, independent of the File Provider framework: enumerating with
/// refresh-on-demand, downloading, uploading with conflict handling, and the cache state.
///
/// The rules it follows:
/// - A folder is only ever changed in the database from a listing that succeeded. A failed listing leaves
///   what was known in place (an error is not an empty folder), so offline browsing still works.
/// - When a file changed on this Mac and on the server, both versions are kept: the server's under the
///   original name, this Mac's as a clearly named conflict copy.
/// - Nothing on the server is deleted unless the person deleted it here, and not if it changed there since.
public final class ConnectionEngine: @unchecked Sendable {
    public let connectionID: UUID
    public let store: RemoteStore
    public let database: ItemDatabase
    public let status: StatusReporter
    public let deviceName: String
    private var scheduler: RefreshScheduler!
    /// Called after the database changed outside an operation the system asked for (a refresh found changes).
    public var onRemoteChanges: (@Sendable () -> Void)?

    /// Names that are never uploaded: Finder and AppleDouble metadata.
    public static func isExcluded(_ name: String) -> Bool {
        name == ".DS_Store" || name.hasPrefix("._") || name == ".localized" || name.hasPrefix(".mw-")
            || name.contains(".mountwell-") && name.hasSuffix(".part")
    }

    public init(connectionID: UUID, store: RemoteStore, database: ItemDatabase, status: StatusReporter, deviceName: String,
                minimumRefreshInterval: TimeInterval = 15, maxConcurrentListings: Int = 2) {
        self.connectionID = connectionID
        self.store = store
        self.database = database
        self.status = status
        self.deviceName = deviceName
        self.scheduler = nil
        self.scheduler = RefreshScheduler(maxConcurrent: maxConcurrentListings, minimumInterval: minimumRefreshInterval) { [weak self] folderID in
            try await self?.performRefresh(folderID: folderID)
        }
    }

    // MARK: - Enumeration

    public enum RefreshOutcome: Sendable, Equatable {
        case refreshed
        /// The server couldn't be reached; cached children are shown.
        case servedFromCache(RemoteError)
    }

    /// Lists a folder from the server (coalesced and rate-limited) and records the result.
    /// Falls back to what was known when the server can't be reached and the folder was listed before.
    @discardableResult
    public func refresh(folderID: String, force: Bool = false) async throws -> RefreshOutcome {
        do {
            try await scheduler.refresh(folderID, force: force)
            return .refreshed
        } catch let error as RemoteError {
            if error == .notFound {
                // The folder itself is gone on the server: that's a real answer, not an error.
                if let record = try database.record(id: folderID), !record.isRoot {
                    try database.remove(id: folderID)
                    onRemoteChanges?()
                }
                throw EngineError.noSuchItem(folderID)
            }
            if let record = try database.record(id: folderID), record.listedAt != nil {
                return .servedFromCache(error)
            }
            throw EngineError.remote(error)
        }
    }

    private func performRefresh(folderID: String) async throws {
        guard let folder = try database.record(id: folderID), folder.isDirectory else { throw RemoteError.notFound }
        let activity = await status.begin(.list, name: folder.isRoot ? "" : folder.name)
        defer { Task { await status.end(activity) } }
        let started = Date()
        do {
            let entries = try await store.list(folder.path).filter { !Self.isExcluded($0.name) }
            let diff = try database.applyListing(directoryID: folderID, entries: entries, listingStartedAt: started)
            await status.succeeded()
            await updateSizes()
            if !diff.isEmpty { onRemoteChanges?() }
        } catch let error as RemoteError {
            await status.failed(error)
            throw error
        }
    }

    /// Refreshes folders seen recently (the working set), a bounded number at a time.
    public func refreshWorkingSet(maxFolders: Int = 20, window: TimeInterval = 30 * 60) async {
        guard let folders = try? database.recentlyListedFolders(since: Date().addingTimeInterval(-window), limit: maxFolders) else { return }
        for folder in folders {
            if Task.isCancelled { return }
            _ = try? await refresh(folderID: folder.id)
        }
    }

    public func invalidate(folderID: String) async {
        await scheduler.invalidate(folderID)
    }

    public func children(of folderID: String, after: String?, limit: Int) throws -> [ItemRecord] {
        try database.children(of: folderID, after: after, limit: limit)
    }

    public func updateSizes() async {
        let cached = (try? database.materializedBytes()) ?? 0
        let known = (try? database.knownBytes()) ?? 0
        await status.setSizes(cached: cached, known: known, space: nil)
    }

    // MARK: - Downloading

    /// Downloads an item's content (or a range of it) into `destination`. Returns the record that matches
    /// the downloaded content.
    public func fetch(id: String, to destination: URL, range: Range<Int64>? = nil, progress: TransferProgress? = nil) async throws -> ItemRecord {
        guard let record = try database.record(id: id) else { throw EngineError.noSuchItem(id) }
        guard !record.isDirectory else { throw EngineError.local("Folders have no content to download") }
        let activity = await status.begin(.download, name: record.name, total: range.map { $0.upperBound - $0.lowerBound } ?? record.size)
        defer { Task { await status.end(activity) } }
        do {
            // Check the server's current version first, so the content and the version handed back agree.
            let current = try await store.stat(record.path)
            var updated = record
            if current.contentToken != record.contentToken {
                updated = try database.upsert(current, id: id)
                onRemoteChanges?()
            }
            try await store.download(record.path, to: destination, range: range) { [status] done in
                progress?(done)
                Task { await status.progress(activity, done: done) }
            }
            try database.touch(id: id, at: Date())
            await status.succeeded(synced: false)
            return updated
        } catch let error as RemoteError {
            if error == .notFound {
                try? database.remove(id: id)
                onRemoteChanges?()
                throw EngineError.noSuchItem(id)
            }
            await status.failed(error)
            throw EngineError.remote(error)
        }
    }

    // MARK: - Creating

    public struct WriteResult: Sendable {
        public var record: ItemRecord
        /// The system should download the server's content again (the server's version won a conflict).
        public var needsFetch: Bool
        /// The local change was saved under another name (a conflict copy).
        public var conflictCopy: ItemRecord?
    }

    public func create(parentID: String, name: String, isDirectory: Bool, contents: URL?, mayAlreadyExist: Bool = false,
                       progress: TransferProgress? = nil) async throws -> WriteResult {
        guard !Self.isExcluded(name) else { throw EngineError.excluded }
        guard RemotePath.isValidName(name) else { throw EngineError.local("Invalid name") }
        guard let parent = try database.record(id: parentID), parent.isDirectory else { throw EngineError.noSuchItem(parentID) }
        let path = parent.path.appending(name)
        do {
            if isDirectory {
                do {
                    let entry = try await store.createDirectory(path)
                    let record = try database.upsert(entry)
                    await status.succeeded()
                    return WriteResult(record: record, needsFetch: false)
                } catch RemoteError.alreadyExists {
                    // The same folder was made on both sides: they merge.
                    let entry = try await store.stat(path)
                    guard entry.isDirectory else { throw EngineError.collision(existingID: try database.upsert(entry).id) }
                    return WriteResult(record: try database.upsert(entry), needsFetch: false)
                }
            }
            guard let contents else { throw EngineError.local("No contents") }
            if let existing = try await statIfExists(path) {
                if mayAlreadyExist, !existing.isDirectory, let size = try? FileManager.default.attributesOfItem(atPath: contents.path)[.size] as? NSNumber,
                   size.int64Value == existing.size {
                    // Re-import after a reset: the server already has it.
                    return WriteResult(record: try database.upsert(existing), needsFetch: false)
                }
                // Both sides created a file with this name: keep both. This Mac's goes up as a conflict copy.
                _ = try database.upsert(existing)
                onRemoteChanges?()
                let copy = try await uploadConflictCopy(of: contents, originalName: name, parentPath: parent.path, progress: progress)
                return WriteResult(record: copy, needsFetch: false, conflictCopy: copy)
            }
            let record = try await upload(contents, to: path, existingID: nil, progress: progress)
            return WriteResult(record: record, needsFetch: false)
        } catch let error as RemoteError {
            await status.failed(error)
            throw EngineError.remote(error)
        }
    }

    // MARK: - Modifying

    /// Applies a change made on this Mac.
    /// - Parameters:
    ///   - baseContentVersion: the content version the local edit started from.
    public func modify(id: String, newName: String?, newParentID: String?, contents: URL?, baseContentVersion: String?,
                       lastUsed: Date? = nil, progress: TransferProgress? = nil) async throws -> WriteResult {
        guard var record = try database.record(id: id) else { throw EngineError.noSuchItem(id) }
        if let lastUsed { try database.touch(id: id, at: lastUsed) }
        do {
            // 1. Rename or move.
            if newName != nil || newParentID != nil {
                let parentPath: RemotePath
                if let newParentID {
                    guard let parent = try database.record(id: newParentID), parent.isDirectory else { throw EngineError.noSuchItem(newParentID) }
                    parentPath = parent.path
                } else {
                    parentPath = record.path.parent
                }
                let name = newName ?? record.name
                guard RemotePath.isValidName(name) else { throw EngineError.local("Invalid name") }
                let destination = parentPath.appending(name)
                if destination != record.path {
                    let activity = await status.begin(.move, name: name)
                    defer { Task { await status.end(activity) } }
                    do {
                        let moved = try await store.move(record.path, to: destination, isDirectory: record.isDirectory)
                        try database.move(id: id, to: destination)
                        record = try database.upsert(moved, id: id)
                    } catch RemoteError.alreadyExists {
                        let occupant = try? await store.stat(destination)
                        let existingID = try occupant.map { try database.upsert($0).id } ?? ""
                        throw EngineError.collision(existingID: existingID)
                    } catch RemoteError.notFound {
                        // Gone on the server: tell the system.
                        try database.remove(id: id)
                        onRemoteChanges?()
                        throw EngineError.noSuchItem(id)
                    }
                }
            }

            // 2. New contents.
            guard let contents, !record.isDirectory else {
                await status.succeeded()
                return WriteResult(record: record, needsFetch: false)
            }
            let current = try await statIfExists(record.path)
            if let current, !current.isDirectory, let base = baseContentVersion, current.contentToken != base {
                // Changed on both sides. Keep the server's under the original name; upload ours as a conflict copy.
                let serverVersion = try database.upsert(current, id: id)
                let copy = try await uploadConflictCopy(of: contents, originalName: record.name, parentPath: record.path.parent, progress: progress)
                onRemoteChanges?()
                Log.sync.notice("Conflict kept both versions")
                return WriteResult(record: serverVersion, needsFetch: true, conflictCopy: copy)
            }
            // Deleted on the server meanwhile, or unchanged there: upload (re-creating it if needed).
            let uploaded = try await upload(contents, to: record.path, existingID: id, progress: progress)
            return WriteResult(record: uploaded, needsFetch: false)
        } catch let error as RemoteError {
            await status.failed(error)
            throw EngineError.remote(error)
        }
    }

    /// The item at `path`, or nil when the server says there is none. Any other failure is thrown: "couldn't check"
    /// must never be taken as "nothing there", or an upload could replace a file nobody looked at.
    private func statIfExists(_ path: RemotePath) async throws -> RemoteEntry? {
        do { return try await store.stat(path) } catch RemoteError.notFound { return nil }
    }

    private func upload(_ contents: URL, to path: RemotePath, existingID: String?, progress: TransferProgress?) async throws -> ItemRecord {
        let size = (try? FileManager.default.attributesOfItem(atPath: contents.path)[.size] as? NSNumber)?.int64Value ?? 0
        let activity = await status.begin(.upload, name: path.name, total: size)
        defer { Task { await status.end(activity) } }
        let entry = try await store.upload(from: contents, to: path) { [status] done in
            progress?(done)
            Task { await status.progress(activity, done: done) }
        }
        let record = try database.upsert(entry, id: existingID)
        try database.setMaterialized(id: record.id, true)
        await status.succeeded()
        await updateSizes()
        return record
    }

    private func uploadConflictCopy(of contents: URL, originalName: String, parentPath: RemotePath, progress: TransferProgress?) async throws -> ItemRecord {
        let siblings = Set(try await store.list(parentPath).map(\.name))
        let name = ConflictNamer.conflictName(for: originalName, device: deviceName, date: Date(), taken: siblings)
        return try await upload(contents, to: parentPath.appending(name), existingID: nil, progress: progress)
    }

    // MARK: - Deleting

    public func delete(id: String, baseContentVersion: String?, recursive: Bool) async throws {
        guard let record = try database.record(id: id) else { return }
        guard !record.isRoot else { throw EngineError.local("Can't delete the top folder") }
        let activity = await status.begin(.delete, name: record.name)
        defer { Task { await status.end(activity) } }
        do {
            let current: RemoteEntry
            do {
                current = try await store.stat(record.path)
            } catch RemoteError.notFound {
                try database.remove(id: id)
                return
            }
            if !record.isDirectory, let base = baseContentVersion, current.contentToken != base {
                // Changed on the server since this Mac saw it: don't lose that change.
                let updated = try database.upsert(current, id: id)
                throw EngineError.deletionRejected(updated)
            }
            if record.isDirectory && !recursive {
                let children = try await store.list(record.path)
                if !children.isEmpty { throw EngineError.directoryNotEmpty }
            }
            try await store.delete(record.path, isDirectory: record.isDirectory)
            try database.remove(id: id)
            await status.succeeded()
            await updateSizes()
        } catch let error as RemoteError {
            await status.failed(error)
            throw EngineError.remote(error)
        }
    }

    // MARK: - Keep Downloaded

    public func setPinned(ids: [String], pinned: Bool) throws {
        for id in ids { try database.setPinned(id: id, pinned: pinned) }
    }

    public func isPinned(id: String) -> Bool {
        (try? database.isEffectivelyPinned(id: id)) ?? false
    }

    /// Which downloaded files to remove to get under the cache limit.
    public func evictionPlan(limit: Int64, protected: Set<String> = []) -> [CacheEntry] {
        let entries = (try? database.materializedFiles()) ?? []
        return CachePlanner.evictionPlan(entries: entries, limit: limit, protected: protected)
    }
}

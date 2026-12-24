import FileProvider
import Foundation
import MountwellCore
import MountwellTransports
import Network

/// Everything one domain (connection) needs inside the extension process.
final class ExtensionContext: @unchecked Sendable {
    let domain: NSFileProviderDomain
    let connectionID: UUID
    let engine: ConnectionEngine
    let container: SharedContainer
    let manager: NSFileProviderManager?
    private let connectionsStore: ConnectionsStore
    private let store: ReloadableStore
    private let settingsLock = NSLock()
    private var settingsInUse: ConnectionSettings
    private var observations: [DarwinObservation] = []
    private let pathMonitor = NWPathMonitor()
    private var workingSetTask: Task<Void, Never>?
    private var wasOffline = false
    private let signalLock = NSLock()
    private var signalScheduled = false

    /// Builds the context, or throws a system error the File Provider framework shows (not signed in, etc.).
    init(domain: NSFileProviderDomain) throws {
        self.domain = domain
        guard let id = UUID(uuidString: domain.identifier.rawValue) else { throw NSFileProviderError(.providerDomainNotFound) }
        connectionID = id
        guard let container = SharedContainer.appGroup() else { throw NSFileProviderError(.cannotSynchronize) }
        self.container = container
        connectionsStore = ConnectionsStore(container: container)
        manager = NSFileProviderManager(for: domain)

        let database = try ItemDatabase(url: container.databaseURL(for: id))
        let status = StatusReporter(id: id, board: StatusBoard(container: container))
        let settings = ConnectionSettings(config: try? connectionsStore.connection(id: id),
                                          secret: try? KeychainSecretStore().secret(for: id))
        settingsInUse = settings
        store = ReloadableStore(settings.makeStore(resumeStore: database))
        engine = ConnectionEngine(connectionID: id, store: store, database: database, status: status,
                                  deviceName: Host.current().localizedName ?? "this Mac")
        engine.onRemoteChanges = { [weak self] in self?.signalWorkingSet() }

        observations.append(DarwinNotification.observe(MountwellIdentity.retryNotification) { [weak self] in self?.retryNow() })
        observations.append(DarwinNotification.observe(MountwellIdentity.configNotification) { [weak self] in
            Task { await self?.reloadSettings() }
        })
        startNetworkMonitor()
        startWorkingSetRefresh()
        Log.sync.info("Extension context ready")
    }

    deinit {
        pathMonitor.cancel()
        workingSetTask?.cancel()
    }

    func invalidate() {
        workingSetTask?.cancel()
        pathMonitor.cancel()
        observations.removeAll()
        let store = engine.store
        Task { await store.close() }
    }

    /// Picks up an edited connection (new password, address or trusted key) without waiting for the system to
    /// restart the extension.
    private func reloadSettings() async {
        // Unreadable right now: keep what works.
        guard let settings = try? ConnectionSettings(config: connectionsStore.connection(id: connectionID),
                                                     secret: KeychainSecretStore().secret(for: connectionID)) else { return }
        let changed = settingsLock.withLock {
            guard settingsInUse != settings else { return false }
            settingsInUse = settings
            return true
        }
        if changed { await store.replace(with: settings.makeStore(resumeStore: engine.database)) }
    }

    func item(for record: ItemRecord) -> FileProviderItem {
        FileProviderItem(record, pinned: engine.isPinned(id: record.id))
    }

    // MARK: - Signalling the system

    /// Tells the system the working set changed, at most a few times a second.
    func signalWorkingSet() {
        signalLock.lock()
        if signalScheduled { signalLock.unlock(); return }
        signalScheduled = true
        signalLock.unlock()
        DispatchQueue.global().asyncAfter(deadline: .now() + 0.3) { [weak self] in
            guard let self else { return }
            self.signalLock.lock()
            self.signalScheduled = false
            self.signalLock.unlock()
            self.manager?.signalEnumerator(for: .workingSet) { _ in }
        }
    }

    /// The app asked to retry, or the network came back: lift the back-off and look again.
    func retryNow() {
        Task {
            await reloadSettings()
            await engine.status.clearProblem()
            manager?.signalErrorResolved(NSFileProviderError(.serverUnreachable)) { _ in }
            manager?.signalErrorResolved(NSFileProviderError(.notAuthenticated)) { _ in }
            _ = try? await engine.refresh(folderID: ItemRecord.rootID, force: true)
            signalWorkingSet()
        }
    }

    private func startNetworkMonitor() {
        pathMonitor.pathUpdateHandler = { [weak self] path in
            guard let self else { return }
            if path.status == .satisfied {
                if self.wasOffline { self.retryNow() }
                self.wasOffline = false
            } else {
                self.wasOffline = true
            }
        }
        pathMonitor.start(queue: DispatchQueue(label: "com.macloving.mountwell.network"))
    }

    /// While the extension runs, refresh folders seen recently, every few minutes. Bounded and coalesced.
    private func startWorkingSetRefresh() {
        let interval = max(60, connectionsStore.loadSettings().refreshInterval)
        workingSetTask = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(interval))
                guard let self, !Task.isCancelled else { return }
                await self.engine.refreshWorkingSet()
            }
        }
    }

    // MARK: - Cache limit

    /// Re-reads which files are downloaded and evicts the least recently used unpinned ones above the limit.
    func materializedItemsChanged() async {
        guard let manager else { return }
        let ids = await MaterializedCollector.collect(manager.enumeratorForMaterializedItems())
        try? engine.database.replaceMaterialized(with: ids)
        await engine.updateSizes()
        let limit = connectionsStore.loadSettings().cacheLimitBytes
        let plan = engine.evictionPlan(limit: limit)
        for entry in plan {
            do {
                try await manager.evictItem(identifier: ItemID.system(entry.id))
                Log.cache.info("Evicted a file to stay under the cache limit")
            } catch {
                // In use or not evictable right now; try the next one.
                continue
            }
        }
        if !plan.isEmpty { await engine.updateSizes() }
    }
}

/// Gathers the identifiers of every downloaded item.
private final class MaterializedCollector: NSObject, NSFileProviderEnumerationObserver, @unchecked Sendable {
    private var ids = Set<String>()
    private var continuation: CheckedContinuation<Set<String>, Never>?
    private let enumerator: NSFileProviderEnumerator

    private init(_ enumerator: NSFileProviderEnumerator) {
        self.enumerator = enumerator
    }

    static func collect(_ enumerator: NSFileProviderEnumerator) async -> Set<String> {
        let collector = MaterializedCollector(enumerator)
        return await withCheckedContinuation { continuation in
            collector.continuation = continuation
            enumerator.enumerateItems(for: collector, startingAt: NSFileProviderPage(NSFileProviderPage.initialPageSortedByName as Data))
        }
    }

    func didEnumerate(_ updatedItems: [NSFileProviderItemProtocol]) {
        for item in updatedItems { ids.insert(ItemID.local(item.itemIdentifier)) }
    }

    func finishEnumerating(upTo nextPage: NSFileProviderPage?) {
        if let nextPage {
            enumerator.enumerateItems(for: self, startingAt: nextPage)
        } else {
            continuation?.resume(returning: ids)
            continuation = nil
        }
    }

    func finishEnumeratingWithError(_ error: Error) {
        continuation?.resume(returning: ids)
        continuation = nil
    }
}

/// What a connection's backend is built from.
private struct ConnectionSettings: Equatable {
    var config: ConnectionConfig?
    var secret: ConnectionSecret?

    func makeStore(resumeStore: ItemDatabase) -> RemoteStore {
        guard let config else { return UnavailableStore(error: .invalidConfiguration("This connection was removed in Mountwell.")) }
        do {
            return try StoreFactory.make(config: config, secret: secret, resumeStore: resumeStore)
        } catch {
            return UnavailableStore(error: (error as? RemoteError) ?? .invalidConfiguration("This connection's settings are incomplete."))
        }
    }
}

/// Stands in for a connection that can't be built (removed, incomplete): every call fails with a clear error.
struct UnavailableStore: RemoteStore {
    let error: RemoteError
    var capabilities: RemoteCapabilities { RemoteCapabilities(cheapFolderMove: false, atomicRenameUpload: false, rangeReads: false, realFolders: true) }
    func validate() async throws { throw error }
    func list(_ directory: RemotePath) async throws -> [RemoteEntry] { throw error }
    func stat(_ path: RemotePath) async throws -> RemoteEntry { throw error }
    func download(_ path: RemotePath, to destination: URL, range: Range<Int64>?, progress: TransferProgress?) async throws { throw error }
    func upload(from source: URL, to path: RemotePath, progress: TransferProgress?) async throws -> RemoteEntry { throw error }
    func createDirectory(_ path: RemotePath) async throws -> RemoteEntry { throw error }
    func move(_ from: RemotePath, to: RemotePath, isDirectory: Bool) async throws -> RemoteEntry { throw error }
    func delete(_ path: RemotePath, isDirectory: Bool) async throws { throw error }
}

/// Turns Mountwell's errors into the errors the File Provider system understands.
enum ErrorMapping {
    static func system(_ error: Error) -> Error {
        if let engine = error as? EngineError {
            switch engine {
            case .noSuchItem(let id): return NSError.fileProviderErrorForNonExistentItem(withIdentifier: ItemID.system(id))
            case .collision: return NSFileProviderError(.filenameCollision)
            case .deletionRejected: return NSFileProviderError(.deletionRejected)
            case .directoryNotEmpty: return NSFileProviderError(.directoryNotEmpty)
            case .excluded: return NSFileProviderError(.excludedFromSync)
            case .remote(let remote): return system(remote)
            case .local: return NSFileProviderError(.cannotSynchronize)
            }
        }
        if let remote = error as? RemoteError {
            switch remote {
            case .unauthorized, .hostKeyChanged, .hostKeyUnknown: return NSFileProviderError(.notAuthenticated)
            case .unreachable, .timedOut: return NSFileProviderError(.serverUnreachable)
            case .insufficientSpace: return NSFileProviderError(.insufficientQuota)
            case .notFound: return NSFileProviderError(.noSuchItem)
            case .alreadyExists: return NSFileProviderError(.filenameCollision)
            case .cancelled: return NSError(domain: NSCocoaErrorDomain, code: NSUserCancelledError)
            case .forbidden: return NSError(domain: NSCocoaErrorDomain, code: NSFileWriteNoPermissionError)
            case .localFileChanged, .checksumMismatch, .server, .protocolError, .notEmpty, .invalidConfiguration:
                return NSFileProviderError(.cannotSynchronize)
            }
        }
        if error is CancellationError { return NSError(domain: NSCocoaErrorDomain, code: NSUserCancelledError) }
        return error
    }
}

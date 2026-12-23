import AppKit
import MountwellCore
import MountwellTransports
import Observation
import ServiceManagement

/// The app's state: saved connections, their live status, settings, and the actions on them.
@Observable
@MainActor
final class AppModel {
    static let shared = AppModel()

    var connections: [ConnectionConfig] = []
    var statuses: [UUID: ConnectionStatus] = [:]
    var finderEnabled: [UUID: Bool] = [:]
    var settings = MountwellSettings()
    var selection: UUID?
    /// A problem reading the saved connections (damaged file set aside, or from a newer Mountwell).
    var storageProblem: String?
    /// The editor sheet: nil when closed.
    var editor: EditorRequest?
    var launchAtLogin = SMAppService.mainApp.status == .enabled

    struct EditorRequest: Identifiable {
        let id = UUID()
        var existing: ConnectionConfig?
        var kind: RemoteKind
    }

    let fixtureMode: Bool
    @ObservationIgnored private let container: SharedContainer?
    @ObservationIgnored private let store: ConnectionsStore?
    @ObservationIgnored let secrets: SecretStore
    @ObservationIgnored private var observations: [DarwinObservation] = []
    @ObservationIgnored private var domainObserver: NSObjectProtocol?

    init(fixtures: Bool = Fixtures.isEnabled) {
        fixtureMode = fixtures
        if fixtures {
            container = nil
            store = nil
            secrets = InMemorySecretStore()
            connections = Fixtures.connections
            statuses = Fixtures.statuses
            finderEnabled = Dictionary(uniqueKeysWithValues: connections.map { ($0.id, true) })
            settings = MountwellSettings(cacheLimitBytes: 10_000_000_000, pausedConnections: [Fixtures.pausedID])
            selection = connections.first?.id
            return
        }
        container = SharedContainer.appGroup()
        store = container.map(ConnectionsStore.init)
        secrets = KeychainSecretStore()
        try? container?.ensureExists()
        load()
        observations.append(DarwinNotification.observe(MountwellIdentity.statusNotification) { [weak self] in
            Task { @MainActor in self?.reloadStatuses() }
        })
        domainObserver = NotificationCenter.default.addObserver(forName: NSNotification.Name("NSFileProviderDomainDidChange"), object: nil, queue: .main) { [weak self] _ in
            Task { @MainActor in await self?.refreshFinderStates() }
        }
        Task { await refreshFinderStates() }
        Task { await reconcileDomains() }
        #if DEBUG
        addLocalTestServersIfAsked()
        #endif
    }

    #if DEBUG
    /// Debug only: `-MountwellAddLocalServers '<json>'` adds connections to the local test servers
    /// (script/acceptance.sh builds the JSON from script/test-servers.sh). Never in Release builds.
    private func addLocalTestServersIfAsked() {
        struct Entry: Decodable { var config: ConnectionConfig; var secret: ConnectionSecret }
        // Read the raw argument: the arguments domain of UserDefaults would parse JSON-looking text as a plist.
        let args = ProcessInfo.processInfo.arguments
        guard let index = args.firstIndex(of: "-MountwellAddLocalServers"), index + 1 < args.count else { return }
        let entries: [Entry]
        do {
            entries = try JSONDecoder().decode([Entry].self, from: Data(args[index + 1].utf8))
        } catch {
            print("Mountwell: couldn't read the test servers: \(error)")
            return
        }
        print("Mountwell: adding \(entries.count) test connections; shared folder: \(container?.root.path ?? "none")")
        for entry in entries where entry.config.isLoopback && !connections.contains(where: { $0.id == entry.config.id }) {
            connections.append(entry.config)
            try? secrets.setSecret(entry.secret, for: entry.config.id)
        }
        try? persist()
        Task {
            for entry in entries {
                do { try await DomainService.add(entry.config) } catch { print("Mountwell: adding \(entry.config.name) failed: \(error)") }
            }
            await refreshFinderStates()
            print("Mountwell: Finder states \(finderEnabled)")
        }
    }
    #endif

    // MARK: - Loading

    func load() {
        guard let store else {
            storageProblem = "Mountwell can't open its shared folder. Reinstall Mountwell from macloving.app."
            return
        }
        do {
            connections = try store.load()
            storageProblem = nil
        } catch VersionedFileError.newerFormat {
            storageProblem = "Your connections were saved by a newer version of Mountwell. Update Mountwell to see them."
        } catch VersionedFileError.damaged(let name) {
            storageProblem = "The list of connections was damaged and has been set aside as \(name). Add your connections again."
            connections = []
        } catch {
            storageProblem = "Mountwell couldn't read your connections."
        }
        settings = store.loadSettings()
        if selection == nil { selection = connections.first?.id }
        reloadStatuses()
    }

    func reloadStatuses() {
        guard let container, !fixtureMode else { return }
        let board = StatusBoard(container: container)
        var result: [UUID: ConnectionStatus] = [:]
        for connection in connections {
            var status = board.read(connection.id) ?? ConnectionStatus()
            if isPaused(connection.id) { status.state = .paused }
            result[connection.id] = status
        }
        statuses = result
    }

    func refreshFinderStates() async {
        guard !fixtureMode else { return }
        finderEnabled = await DomainService.enabledStates()
    }

    /// Makes sure every saved connection has its Finder location (after a reinstall, say).
    private func reconcileDomains() async {
        guard !fixtureMode else { return }
        let existing = await DomainService.enabledStates()
        for connection in connections where existing[connection.id] == nil {
            try? await DomainService.add(connection)
        }
        await refreshFinderStates()
    }

    private func persist() throws {
        guard let store else { return }
        try store.save(connections)
        DarwinNotification.post(MountwellIdentity.configNotification)
    }

    func saveSettings() {
        guard let store else { return }
        try? store.saveSettings(settings)
        DarwinNotification.post(MountwellIdentity.configNotification)
    }

    // MARK: - Queries

    func status(for id: UUID) -> ConnectionStatus { statuses[id] ?? ConnectionStatus(state: isPaused(id) ? .paused : .clear) }
    func isPaused(_ id: UUID) -> Bool { settings.pausedConnections.contains(id) }
    func connection(_ id: UUID?) -> ConnectionConfig? { connections.first { $0.id == id } }

    /// The state across every connection, for the menu bar mark.
    var overallState: ConnectionStatus.State {
        let states = connections.map { status(for: $0.id).state }
        if states.contains(.blocked) { return .blocked }
        if states.contains(.working) { return .working }
        if !states.isEmpty && states.allSatisfy({ $0 == .paused }) { return .paused }
        return .clear
    }

    var totalCachedBytes: Int64 { connections.reduce(0) { $0 + status(for: $1.id).cachedBytes } }

    // MARK: - Adding, editing, removing

    /// Checks the details against the server. For SFTP, returns the host key seen when none was trusted yet.
    func test(_ config: ConnectionConfig, secret: ConnectionSecret) async throws -> String? {
        let seen = HostKeyBox()
        let store = try StoreFactory.make(config: config, secret: secret, onHostKey: { seen.set($0) })
        defer { Task { await store.close() } }
        try await store.validate()
        return seen.value
    }

    func save(_ config: ConnectionConfig, secret: ConnectionSecret?) async throws {
        if let secret { try secrets.setSecret(secret, for: config.id) }
        if let index = connections.firstIndex(where: { $0.id == config.id }) {
            connections[index] = config
        } else {
            connections.append(config)
        }
        try persist()
        selection = config.id
        guard !fixtureMode else { return }
        try await DomainService.add(config)
        await DomainService.retry(config.id)
        DarwinNotification.post(MountwellIdentity.retryNotification)
        await refreshFinderStates()
    }

    func secret(for id: UUID) -> ConnectionSecret? {
        try? secrets.secret(for: id)
    }

    /// Removes a connection from this Mac. Nothing on the server is touched.
    /// Returns the folder where unsent files were kept, if any.
    func remove(_ config: ConnectionConfig, keepUnsentFiles: Bool) async throws -> URL? {
        var preserved: URL?
        if !fixtureMode {
            preserved = try await DomainService.remove(config, keepUnsentFiles: keepUnsentFiles)
            try? secrets.removeSecret(for: config.id)
            container?.removeState(for: config.id)
        }
        connections.removeAll { $0.id == config.id }
        settings.pausedConnections.removeAll { $0 == config.id }
        statuses[config.id] = nil
        try persist()
        saveSettings()
        if selection == config.id { selection = connections.first?.id }
        return preserved
    }

    func pendingUploads(for id: UUID) async -> Int {
        fixtureMode ? (statuses[id]?.pendingUploads ?? 0) : await DomainService.pendingCount(for: id)
    }

    // MARK: - Actions

    func togglePause(_ id: UUID) {
        let pausing = !isPaused(id)
        if pausing { settings.pausedConnections.append(id) } else { settings.pausedConnections.removeAll { $0 == id } }
        saveSettings()
        var status = self.status(for: id)
        status.state = pausing ? .paused : (status.problem != nil ? .blocked : .clear)
        statuses[id] = status
        guard !fixtureMode else { return }
        Task {
            if pausing { try? await DomainService.pause(id) } else {
                try? await DomainService.resume(id)
                await DomainService.retry(id)
            }
            reloadStatuses()
        }
    }

    func retry(_ id: UUID) {
        guard !fixtureMode else {
            statuses[id]?.problem = nil
            statuses[id]?.state = .clear
            return
        }
        DarwinNotification.post(MountwellIdentity.retryNotification)
        Task { await DomainService.retry(id) }
    }

    func showInFinder(_ id: UUID) {
        Task {
            guard let url = await DomainService.userVisibleURL(for: id) else {
                NSSound.beep()
                return
            }
            NSWorkspace.shared.activateFileViewerSelecting([url])
        }
    }

    func openFinderSettings() {
        // System Settings › General › Login Items & Extensions, where File Provider locations are turned on.
        if let url = URL(string: "x-apple.systempreferences:com.apple.LoginItems-Settings.extension") {
            NSWorkspace.shared.open(url)
        }
    }

    func setLaunchAtLogin(_ on: Bool) {
        do {
            if on { try SMAppService.mainApp.register() } else { try SMAppService.mainApp.unregister() }
        } catch {
            Log.app.error("Launch at login change failed")
        }
        launchAtLogin = SMAppService.mainApp.status == .enabled
    }
}

private final class HostKeyBox: @unchecked Sendable {
    private let lock = NSLock()
    private var key: String?
    func set(_ value: String) { lock.lock(); key = value; lock.unlock() }
    var value: String? { lock.lock(); defer { lock.unlock() }; return key }
}

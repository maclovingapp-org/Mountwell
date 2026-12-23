import Foundation

/// App-wide settings shared with the extension.
public struct MountwellSettings: Codable, Hashable, Sendable {
    /// Downloaded files Mountwell keeps before removing the least recently used ones (pinned files never count
    /// against eviction). Default 10 GB.
    public var cacheLimitBytes: Int64
    /// How often folders in the working set are checked for changes, in seconds.
    public var refreshInterval: TimeInterval
    /// Interface text size step: 0 standard, 1 large, 2 larger.
    public var textSizeStep: Int
    /// Connections the person paused.
    public var pausedConnections: [UUID]

    public static let defaultCacheLimit: Int64 = 10 * 1_000_000_000

    public init(cacheLimitBytes: Int64 = MountwellSettings.defaultCacheLimit, refreshInterval: TimeInterval = 300, textSizeStep: Int = 0,
                pausedConnections: [UUID] = []) {
        self.cacheLimitBytes = cacheLimitBytes
        self.refreshInterval = refreshInterval
        self.textSizeStep = textSizeStep
        self.pausedConnections = pausedConnections
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        cacheLimitBytes = try c.decodeIfPresent(Int64.self, forKey: .cacheLimitBytes) ?? Self.defaultCacheLimit
        refreshInterval = try c.decodeIfPresent(TimeInterval.self, forKey: .refreshInterval) ?? 300
        textSizeStep = try c.decodeIfPresent(Int.self, forKey: .textSizeStep) ?? 0
        pausedConnections = try c.decodeIfPresent([UUID].self, forKey: .pausedConnections) ?? []
    }
}

/// Saved connections, in the App Group so the extension can read them.
public struct ConnectionsStore: Sendable {
    public static let formatVersion = 1
    private let file: VersionedFile<[ConnectionConfig]>
    private let settingsFile: VersionedFile<MountwellSettings>

    public init(container: SharedContainer) {
        file = VersionedFile(url: container.connectionsURL, currentVersion: Self.formatVersion)
        settingsFile = VersionedFile(url: container.settingsURL, currentVersion: 1)
    }

    public func load() throws -> [ConnectionConfig] {
        try file.read() ?? []
    }

    public func save(_ connections: [ConnectionConfig]) throws {
        try file.write(connections)
    }

    public func connection(id: UUID) throws -> ConnectionConfig? {
        try load().first { $0.id == id }
    }

    public func loadSettings() -> MountwellSettings {
        ((try? settingsFile.read()) ?? nil) ?? MountwellSettings()
    }

    public func saveSettings(_ settings: MountwellSettings) throws {
        try settingsFile.write(settings)
    }
}

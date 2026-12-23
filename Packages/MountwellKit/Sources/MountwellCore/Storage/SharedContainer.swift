import Foundation

/// Files shared by the app and the File Provider extension, inside the App Group container.
public struct SharedContainer: Sendable {
    public let root: URL

    public init(root: URL) {
        self.root = root
    }

    /// The App Group container, or nil when the process isn't entitled to it (unit tests).
    public static func appGroup() -> SharedContainer? {
        guard let url = FileManager.default.containerURL(forSecurityApplicationGroupIdentifier: MountwellIdentity.appGroup) else {
            return nil
        }
        return SharedContainer(root: url.appendingPathComponent("Library/Application Support/Mountwell", isDirectory: true))
    }

    public var connectionsURL: URL { root.appendingPathComponent("Connections.json") }
    public var settingsURL: URL { root.appendingPathComponent("Settings.json") }
    public var statusDirectory: URL { root.appendingPathComponent("Status", isDirectory: true) }

    public func statusURL(for id: UUID) -> URL {
        statusDirectory.appendingPathComponent("\(id.uuidString).json")
    }

    public func domainDirectory(for id: UUID) -> URL {
        root.appendingPathComponent("Domains/\(id.uuidString)", isDirectory: true)
    }

    public func databaseURL(for id: UUID) -> URL {
        domainDirectory(for: id).appendingPathComponent("Items.sqlite")
    }

    public func ensureExists() throws {
        try FileManager.default.createDirectory(at: statusDirectory, withIntermediateDirectories: true)
    }

    /// Removes a connection's local state (database, status). Never touches anything on the server.
    public func removeState(for id: UUID) {
        try? FileManager.default.removeItem(at: domainDirectory(for: id))
        try? FileManager.default.removeItem(at: statusURL(for: id))
    }
}

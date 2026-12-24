import Foundation

/// What a connection is doing, written by the File Provider extension and read by the menu bar panel.
public struct ConnectionStatus: Codable, Hashable, Sendable {
    public enum State: String, Codable, Sendable {
        /// Up to date.
        case clear
        /// Transferring or listing.
        case working
        /// Stopped by an error the person needs to act on, or waiting for the network.
        case blocked
        /// Paused by the person.
        case paused
    }

    public struct Activity: Codable, Hashable, Sendable, Identifiable {
        public enum Kind: String, Codable, Sendable { case upload, download, list, delete, move }
        public var id: String
        public var kind: Kind
        /// File or folder name only, never a full path.
        public var name: String
        public var bytesDone: Int64
        public var bytesTotal: Int64
        public var startedAt: Date

        public init(id: String, kind: Kind, name: String, bytesDone: Int64 = 0, bytesTotal: Int64 = 0, startedAt: Date = Date()) {
            self.id = id
            self.kind = kind
            self.name = name
            self.bytesDone = bytesDone
            self.bytesTotal = bytesTotal
            self.startedAt = startedAt
        }

        public var fraction: Double? {
            bytesTotal > 0 ? min(1, Double(bytesDone) / Double(bytesTotal)) : nil
        }
    }

    public struct Problem: Codable, Hashable, Sendable {
        public var code: String
        public var explanation: String
        public var date: Date
        /// The person can retry from the panel.
        public var retryable: Bool
        /// The fix is in the connection's settings (sign-in details, host key).
        public var needsSettings: Bool

        public init(code: String, explanation: String, date: Date = Date(), retryable: Bool, needsSettings: Bool) {
            self.code = code
            self.explanation = explanation
            self.date = date
            self.retryable = retryable
            self.needsSettings = needsSettings
        }
    }

    public var state: State
    public var activities: [Activity]
    public var problem: Problem?
    public var lastSyncedAt: Date?
    /// Bytes downloaded on this Mac.
    public var cachedBytes: Int64
    /// Bytes of every file seen on the server so far.
    public var knownBytes: Int64
    public var space: SpaceInfo?
    public var pendingUploads: Int
    public var updatedAt: Date

    public init(state: State = .clear, activities: [Activity] = [], problem: Problem? = nil, lastSyncedAt: Date? = nil,
                cachedBytes: Int64 = 0, knownBytes: Int64 = 0, space: SpaceInfo? = nil, pendingUploads: Int = 0, updatedAt: Date = Date()) {
        self.state = state
        self.activities = activities
        self.problem = problem
        self.lastSyncedAt = lastSyncedAt
        self.cachedBytes = cachedBytes
        self.knownBytes = knownBytes
        self.space = space
        self.pendingUploads = pendingUploads
        self.updatedAt = updatedAt
    }

    public static func problem(for error: RemoteError) -> Problem {
        let needsSettings: Bool
        switch error {
        case .unauthorized, .hostKeyChanged, .hostKeyUnknown, .invalidConfiguration, .forbidden: needsSettings = true
        default: needsSettings = false
        }
        return Problem(code: error.code, explanation: error.explanation, retryable: error != .cancelled, needsSettings: needsSettings)
    }
}

/// Reads and writes status files and posts the cross-process change notification.
public struct StatusBoard: Sendable {
    public let container: SharedContainer

    public init(container: SharedContainer) {
        self.container = container
    }

    public func read(_ id: UUID) -> ConnectionStatus? {
        guard let data = try? Data(contentsOf: container.statusURL(for: id)) else { return nil }
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        return try? decoder.decode(ConnectionStatus.self, from: data)
    }

    public func write(_ status: ConnectionStatus, for id: UUID) {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        guard let data = try? encoder.encode(status) else { return }
        try? FileManager.default.createDirectory(at: container.statusDirectory, withIntermediateDirectories: true)
        try? data.write(to: container.statusURL(for: id), options: .atomic)
        DarwinNotification.post(MountwellIdentity.statusNotification)
    }
}

/// Cross-process notifications through the Darwin notify center (works across the sandbox).
public enum DarwinNotification {
    public static func post(_ name: String) {
        CFNotificationCenterPostNotification(
            CFNotificationCenterGetDarwinNotifyCenter(), CFNotificationName(name as CFString), nil, nil, true
        )
    }

    /// Calls `handler` on the main queue whenever `name` is posted. Keep the returned token alive.
    public static func observe(_ name: String, handler: @escaping @Sendable () -> Void) -> DarwinObservation {
        DarwinObservation(name: name, handler: handler)
    }
}

public final class DarwinObservation: @unchecked Sendable {
    private let name: String
    fileprivate let handler: @Sendable () -> Void

    init(name: String, handler: @escaping @Sendable () -> Void) {
        self.name = name
        self.handler = handler
        let observer = Unmanaged.passUnretained(self).toOpaque()
        CFNotificationCenterAddObserver(
            CFNotificationCenterGetDarwinNotifyCenter(), observer,
            { _, observer, _, _, _ in
                guard let observer else { return }
                let me = Unmanaged<DarwinObservation>.fromOpaque(observer).takeUnretainedValue()
                let handler = me.handler
                DispatchQueue.main.async { handler() }
            },
            name as CFString, nil, .deliverImmediately
        )
    }

    deinit {
        CFNotificationCenterRemoveObserver(
            CFNotificationCenterGetDarwinNotifyCenter(), Unmanaged.passUnretained(self).toOpaque(),
            CFNotificationName(name as CFString), nil
        )
    }
}

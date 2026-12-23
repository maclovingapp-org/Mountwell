import FileProvider
import Foundation
import MountwellCore

/// The File Provider side of the app: one domain per connection.
enum DomainService {
    static func domain(for config: ConnectionConfig) -> NSFileProviderDomain {
        NSFileProviderDomain(identifier: NSFileProviderDomainIdentifier(config.id.uuidString), displayName: config.name)
    }

    /// Adds the domain, or updates its name if it exists.
    static func add(_ config: ConnectionConfig) async throws {
        try await NSFileProviderManager.add(domain(for: config))
    }

    static func remove(_ config: ConnectionConfig, keepUnsentFiles: Bool) async throws -> URL? {
        let mode: NSFileProviderManager.DomainRemovalMode = keepUnsentFiles ? .preserveDirtyUserData : .removeAll
        return try await NSFileProviderManager.remove(domain(for: config), mode: mode)
    }

    static func manager(for id: UUID) async -> NSFileProviderManager? {
        guard let domain = try? await NSFileProviderManager.domains().first(where: { $0.identifier.rawValue == id.uuidString }) else {
            return nil
        }
        return NSFileProviderManager(for: domain)
    }

    /// Whether each domain is turned on in Finder (System Settings can turn a location off).
    static func enabledStates() async -> [UUID: Bool] {
        guard let domains = try? await NSFileProviderManager.domains() else { return [:] }
        var result: [UUID: Bool] = [:]
        for domain in domains {
            if let id = UUID(uuidString: domain.identifier.rawValue) { result[id] = domain.userEnabled }
        }
        return result
    }

    static func userVisibleURL(for id: UUID) async -> URL? {
        guard let manager = await manager(for: id) else { return nil }
        return try? await manager.getUserVisibleURL(for: .rootContainer)
    }

    static func pause(_ id: UUID) async throws {
        try await manager(for: id)?.disconnect(reason: "Paused in Mountwell", options: [])
    }

    static func resume(_ id: UUID) async throws {
        try await manager(for: id)?.reconnect()
    }

    /// Lifts the system's back-off after a sign-in or network problem was fixed, and looks for changes.
    static func retry(_ id: UUID) async {
        guard let manager = await manager(for: id) else { return }
        try? await manager.signalErrorResolved(NSFileProviderError(.notAuthenticated))
        try? await manager.signalErrorResolved(NSFileProviderError(.serverUnreachable))
        try? await manager.signalEnumerator(for: .workingSet)
    }

    /// Items with changes the system hasn't finished sending to the server.
    static func pendingCount(for id: UUID) async -> Int {
        guard let manager = await manager(for: id) else { return 0 }
        return await PendingCounter.count(manager.enumeratorForPendingItems())
    }
}

private final class PendingCounter: NSObject, NSFileProviderEnumerationObserver, @unchecked Sendable {
    private var count = 0
    private var continuation: CheckedContinuation<Int, Never>?
    private let enumerator: NSFileProviderEnumerator

    private init(_ enumerator: NSFileProviderEnumerator) {
        self.enumerator = enumerator
    }

    static func count(_ enumerator: NSFileProviderEnumerator) async -> Int {
        let counter = PendingCounter(enumerator)
        return await withCheckedContinuation { continuation in
            counter.continuation = continuation
            enumerator.enumerateItems(for: counter, startingAt: NSFileProviderPage(NSFileProviderPage.initialPageSortedByName as Data))
        }
    }

    func didEnumerate(_ updatedItems: [NSFileProviderItemProtocol]) {
        count += updatedItems.filter { $0.contentType != .folder }.count
    }

    func finishEnumerating(upTo nextPage: NSFileProviderPage?) {
        if let nextPage {
            enumerator.enumerateItems(for: self, startingAt: nextPage)
        } else {
            enumerator.invalidate()
            continuation?.resume(returning: count)
            continuation = nil
        }
    }

    func finishEnumeratingWithError(_ error: Error) {
        enumerator.invalidate()
        continuation?.resume(returning: count)
        continuation = nil
    }
}

import Foundation

/// Bounded, coalesced folder refreshes.
///
/// - Asking to refresh a folder that's already queued or running joins that request instead of starting
///   another listing.
/// - A folder listed less than `minimumInterval` ago isn't listed again unless forced.
/// - At most `maxConcurrent` listings run at once per connection.
public actor RefreshScheduler {
    public typealias ListOperation = @Sendable (String) async throws -> Void

    private let maxConcurrent: Int
    private let minimumInterval: TimeInterval
    private let clock: @Sendable () -> Date
    private let operation: ListOperation

    private var running: [String: Task<Void, Error>] = [:]
    private var lastCompleted: [String: Date] = [:]
    private var waitingForSlot: [CheckedContinuation<Void, Never>] = []
    private var active = 0

    /// How many listings actually ran (for tests and diagnostics).
    public private(set) var listingsStarted = 0

    public init(maxConcurrent: Int = 2, minimumInterval: TimeInterval = 15, clock: @escaping @Sendable () -> Date = { Date() }, operation: @escaping ListOperation) {
        self.maxConcurrent = max(1, maxConcurrent)
        self.minimumInterval = minimumInterval
        self.clock = clock
        self.operation = operation
    }

    /// Refreshes `folderID`, joining a refresh already in flight. Returns when the listing that covers this
    /// request has finished.
    public func refresh(_ folderID: String, force: Bool = false) async throws {
        if let task = running[folderID] {
            return try await task.value
        }
        if !force, let last = lastCompleted[folderID], clock().timeIntervalSince(last) < minimumInterval {
            return
        }
        let task = Task<Void, Error> {
            await self.acquireSlot()
            defer { self.releaseSlot() }
            try Task.checkCancellation()
            self.noteStarted()
            try await self.operation(folderID)
        }
        running[folderID] = task
        defer { running[folderID] = nil }
        do {
            try await task.value
            lastCompleted[folderID] = clock()
        } catch {
            throw error
        }
    }

    /// Forgets timing for a folder so the next refresh runs (after a local change, say).
    public func invalidate(_ folderID: String) {
        lastCompleted[folderID] = nil
    }

    public func cancelAll() {
        for task in running.values { task.cancel() }
    }

    private func noteStarted() { listingsStarted += 1 }

    private func acquireSlot() async {
        if active < maxConcurrent {
            active += 1
            return
        }
        await withCheckedContinuation { continuation in
            waitingForSlot.append(continuation)
        }
    }

    private func releaseSlot() {
        if waitingForSlot.isEmpty {
            active -= 1
        } else {
            waitingForSlot.removeFirst().resume()
        }
    }
}

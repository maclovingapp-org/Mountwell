import Foundation

/// Keeps one connection's live status and writes it to the shared status board, at most a few times a second.
public actor StatusReporter {
    private let id: UUID
    private let board: StatusBoard?
    private var status: ConnectionStatus
    private var lastWrite = Date.distantPast
    private var pendingWrite = false
    private let minimumGap: TimeInterval = 0.25

    public init(id: UUID, board: StatusBoard?) {
        self.id = id
        self.board = board
        self.status = board?.read(id) ?? ConnectionStatus()
        // A fresh process has no transfers in flight, whatever an earlier one wrote.
        self.status.activities = []
        if status.state == .working { status.state = .clear }
    }

    public var current: ConnectionStatus { status }

    public func begin(_ kind: ConnectionStatus.Activity.Kind, name: String, total: Int64 = 0) -> String {
        let activityID = UUID().uuidString
        status.activities.append(.init(id: activityID, kind: kind, name: name, bytesTotal: total))
        recomputeState()
        flush()
        return activityID
    }

    public func progress(_ activityID: String, done: Int64) {
        guard let index = status.activities.firstIndex(where: { $0.id == activityID }) else { return }
        status.activities[index].bytesDone = done
        flush()
    }

    public func end(_ activityID: String) {
        status.activities.removeAll { $0.id == activityID }
        recomputeState()
        flush(force: true)
    }

    public func succeeded(synced: Bool = true) {
        let hadProblem = status.problem != nil
        status.problem = nil
        if synced { status.lastSyncedAt = Date() }
        recomputeState()
        flush(force: hadProblem)
    }

    public func failed(_ error: RemoteError) {
        guard error != .cancelled, error != .notFound, error != .alreadyExists else { return }
        status.problem = ConnectionStatus.problem(for: error)
        recomputeState()
        flush(force: true)
    }

    public func clearProblem() {
        status.problem = nil
        recomputeState()
        flush(force: true)
    }

    public func setSizes(cached: Int64, known: Int64, space: SpaceInfo?) {
        status.cachedBytes = cached
        status.knownBytes = known
        if let space { status.space = space }
        flush()
    }

    public func setPendingUploads(_ count: Int) {
        status.pendingUploads = count
        flush()
    }

    private func recomputeState() {
        if status.state == .paused { return }
        if status.problem != nil { status.state = .blocked }
        else if !status.activities.isEmpty { status.state = .working }
        else { status.state = .clear }
    }

    /// Writes now if enough time passed, otherwise once shortly after.
    private func flush(force: Bool = false) {
        guard let board else { return }
        let now = Date()
        if force || now.timeIntervalSince(lastWrite) >= minimumGap {
            lastWrite = now
            status.updatedAt = now
            board.write(status, for: id)
        } else if !pendingWrite {
            pendingWrite = true
            Task {
                try? await Task.sleep(for: .milliseconds(Int(minimumGap * 1000)))
                self.deferredFlush()
            }
        }
    }

    private func deferredFlush() {
        pendingWrite = false
        flush(force: true)
    }
}

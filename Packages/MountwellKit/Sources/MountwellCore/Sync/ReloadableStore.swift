import Foundation

/// Passes every call to the connection's current backend, which can be swapped while the extension runs, so new
/// sign-in details work as soon as they're saved.
public final class ReloadableStore: RemoteStore, @unchecked Sendable {
    private let lock = NSLock()
    private var backend: RemoteStore

    public init(_ backend: RemoteStore) { self.backend = backend }

    private var current: RemoteStore { lock.withLock { backend } }

    /// Uses `next` from now on and closes the old backend.
    public func replace(with next: RemoteStore) async {
        let old = lock.withLock {
            let old = backend
            backend = next
            return old
        }
        await old.close()
    }

    public var capabilities: RemoteCapabilities { current.capabilities }
    public func validate() async throws { try await current.validate() }
    public func list(_ directory: RemotePath) async throws -> [RemoteEntry] { try await current.list(directory) }
    public func stat(_ path: RemotePath) async throws -> RemoteEntry { try await current.stat(path) }
    public func download(_ path: RemotePath, to destination: URL, range: Range<Int64>?, progress: TransferProgress?) async throws {
        try await current.download(path, to: destination, range: range, progress: progress)
    }
    public func upload(from source: URL, to path: RemotePath, progress: TransferProgress?) async throws -> RemoteEntry {
        try await current.upload(from: source, to: path, progress: progress)
    }
    public func createDirectory(_ path: RemotePath) async throws -> RemoteEntry { try await current.createDirectory(path) }
    public func move(_ from: RemotePath, to: RemotePath, isDirectory: Bool) async throws -> RemoteEntry {
        try await current.move(from, to: to, isDirectory: isDirectory)
    }
    public func delete(_ path: RemotePath, isDirectory: Bool) async throws { try await current.delete(path, isDirectory: isDirectory) }
    public func spaceInfo() async throws -> SpaceInfo? { try await current.spaceInfo() }
    public func close() async { await current.close() }
}

/// The byte range to download for a partial read, or nil when the request lies outside the file.
public enum PartialRange {
    public static func aligned(location: Int, length: Int, alignment: Int, fileSize: Int, readAhead: Int = 8 * 1024 * 1024) -> Range<Int>? {
        let align = max(alignment, 1)
        guard location >= 0, length >= 0, location < fileSize else { return nil }
        let start = (location / align) * align
        let (requestedEnd, overflow) = location.addingReportingOverflow(length)
        let wanted = min(max(overflow ? fileSize : requestedEnd, start + min(readAhead, fileSize - start)), fileSize)
        let blocks = (wanted - start) / align + ((wanted - start) % align == 0 ? 0 : 1)
        let (span, tooFar) = blocks.multipliedReportingOverflow(by: align)
        let end = tooFar ? fileSize : min(fileSize - start, span) + start
        return start..<end
    }
}

import Foundation

/// A `RemoteStore` backed by a local folder. Used by tests and by the Debug-only fixture mode; never for a
/// person's real connections.
public final class LocalFolderStore: RemoteStore, @unchecked Sendable {
    public let capabilities = RemoteCapabilities(cheapFolderMove: true, atomicRenameUpload: true, rangeReads: true, realFolders: true)
    public let root: URL
    /// When set, every call fails with this error (simulates a dropped connection).
    public var failure: RemoteError? {
        get { lock.withLock { _failure } }
        set { lock.withLock { _failure = newValue } }
    }
    private var _failure: RemoteError?
    private let lock = NSLock()

    public init(root: URL) {
        self.root = root
        try? FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    }

    private func url(_ path: RemotePath) -> URL {
        path.components.reduce(root) { $0.appendingPathComponent($1) }
    }

    private func check() throws {
        if let failure { throw failure }
    }

    private func entry(_ path: RemotePath) throws -> RemoteEntry {
        let u = url(path)
        guard let attrs = try? FileManager.default.attributesOfItem(atPath: u.path) else { throw RemoteError.notFound }
        let isDir = (attrs[.type] as? FileAttributeType) == .typeDirectory
        let size = (attrs[.size] as? NSNumber)?.int64Value ?? 0
        let modified = attrs[.modificationDate] as? Date
        let inode = (attrs[.systemFileNumber] as? NSNumber)?.stringValue
        // An etag that changes with content, like a real server's.
        let etag = isDir ? nil : "\(size)-\(Int64((modified?.timeIntervalSince1970 ?? 0) * 1_000_000))"
        return RemoteEntry(path: path, isDirectory: isDir, size: isDir ? 0 : size, modified: modified, etag: etag, serverID: inode)
    }

    public func validate() async throws { try check() }

    public func list(_ directory: RemotePath) async throws -> [RemoteEntry] {
        try check()
        let names: [String]
        do {
            names = try FileManager.default.contentsOfDirectory(atPath: url(directory).path)
        } catch {
            throw RemoteError.notFound
        }
        return try names.filter(RemotePath.isValidName).map { try entry(directory.appending($0)) }.sorted { $0.path < $1.path }
    }

    public func stat(_ path: RemotePath) async throws -> RemoteEntry {
        try check()
        return try entry(path)
    }

    public func download(_ path: RemotePath, to destination: URL, range: Range<Int64>?, progress: TransferProgress?) async throws {
        try check()
        let source = url(path)
        guard FileManager.default.fileExists(atPath: source.path) else { throw RemoteError.notFound }
        if FileManager.default.fileExists(atPath: destination.path), range == nil { try FileManager.default.removeItem(at: destination) }
        if range == nil {
            try FileManager.default.copyItem(at: source, to: destination)
        } else if let range {
            let reader = try FileHandle(forReadingFrom: source)
            defer { try? reader.close() }
            try reader.seek(toOffset: UInt64(range.lowerBound))
            let data = try reader.read(upToCount: Int(range.upperBound - range.lowerBound)) ?? Data()
            if !FileManager.default.fileExists(atPath: destination.path) { FileManager.default.createFile(atPath: destination.path, contents: nil) }
            let writer = try FileHandle(forWritingTo: destination)
            defer { try? writer.close() }
            try writer.seek(toOffset: UInt64(range.lowerBound))
            try writer.write(contentsOf: data)
        }
        progress?((try? entry(path).size) ?? 0)
    }

    public func upload(from source: URL, to path: RemotePath, progress: TransferProgress?) async throws -> RemoteEntry {
        try check()
        let target = url(path)
        guard FileManager.default.fileExists(atPath: target.deletingLastPathComponent().path) else { throw RemoteError.notFound }
        let temp = target.deletingLastPathComponent().appendingPathComponent(".mw-upload-\(UUID().uuidString)")
        try FileManager.default.copyItem(at: source, to: temp)
        _ = try FileManager.default.replaceItemAt(target, withItemAt: temp)
        let result = try entry(path)
        progress?(result.size)
        return result
    }

    public func createDirectory(_ path: RemotePath) async throws -> RemoteEntry {
        try check()
        if FileManager.default.fileExists(atPath: url(path).path) { throw RemoteError.alreadyExists }
        try FileManager.default.createDirectory(at: url(path), withIntermediateDirectories: false)
        return try entry(path)
    }

    public func move(_ from: RemotePath, to: RemotePath, isDirectory: Bool) async throws -> RemoteEntry {
        try check()
        if FileManager.default.fileExists(atPath: url(to).path) { throw RemoteError.alreadyExists }
        guard FileManager.default.fileExists(atPath: url(from).path) else { throw RemoteError.notFound }
        try FileManager.default.moveItem(at: url(from), to: url(to))
        return try entry(to)
    }

    public func delete(_ path: RemotePath, isDirectory: Bool) async throws {
        try check()
        guard FileManager.default.fileExists(atPath: url(path).path) else { return }
        try FileManager.default.removeItem(at: url(path))
    }
}

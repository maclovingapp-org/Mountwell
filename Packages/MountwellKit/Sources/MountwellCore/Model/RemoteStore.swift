import Foundation

/// One file or folder as the server reports it.
public struct RemoteEntry: Hashable, Sendable, Codable {
    public var path: RemotePath
    public var isDirectory: Bool
    public var size: Int64
    public var modified: Date?
    /// The server's version token (S3 `ETag`, WebDAV `getetag`). SFTP has none.
    public var etag: String?
    /// A server-side identifier that survives renames, where the backend has one (`oc:fileid`).
    public var serverID: String?

    public init(path: RemotePath, isDirectory: Bool, size: Int64 = 0, modified: Date? = nil, etag: String? = nil, serverID: String? = nil) {
        self.path = path
        self.isDirectory = isDirectory
        // Servers can report anything; a negative size would break ranges and progress further on.
        self.size = max(0, size)
        self.modified = modified
        self.etag = etag
        self.serverID = serverID
    }

    public var name: String { path.name }

    /// What identifies this exact content. Folders have no content version.
    public var contentToken: String {
        if isDirectory { return "dir" }
        if let etag, !etag.isEmpty { return "e:" + etag }
        let seconds = modified.flatMap { Int64(exactly: $0.timeIntervalSince1970.rounded()) } ?? 0
        return "s:\(size)-\(seconds)"
    }
}

/// What a backend can and cannot do; the sync engine adapts to it.
public struct RemoteCapabilities: Sendable, Hashable {
    /// Moving a folder is a single cheap server operation (SFTP, WebDAV), not a copy of every object (S3).
    public var cheapFolderMove: Bool
    /// The server can write a file under a temporary name and rename it into place.
    public var atomicRenameUpload: Bool
    /// Range reads are supported (partial downloads).
    public var rangeReads: Bool
    /// Empty folders exist on their own (S3 needs a `name/` marker object).
    public var realFolders: Bool

    public init(cheapFolderMove: Bool, atomicRenameUpload: Bool, rangeReads: Bool, realFolders: Bool) {
        self.cheapFolderMove = cheapFolderMove
        self.atomicRenameUpload = atomicRenameUpload
        self.rangeReads = rangeReads
        self.realFolders = realFolders
    }
}

/// Space the server reports, when it reports any.
public struct SpaceInfo: Sendable, Hashable, Codable {
    public var usedBytes: Int64?
    public var availableBytes: Int64?
    public init(usedBytes: Int64?, availableBytes: Int64?) {
        self.usedBytes = usedBytes
        self.availableBytes = availableBytes
    }
}

/// Reports bytes transferred so far.
public typealias TransferProgress = @Sendable (_ bytesDone: Int64) -> Void

/// The one interface every backend implements. Implementations are safe to call concurrently.
///
/// Rules every implementation follows:
/// - `list` throws when it can't list. It never returns an empty array to mean "something went wrong".
/// - Downloads and uploads stream through files; nothing is held whole in memory.
/// - Paths are relative to the connection's root folder.
public protocol RemoteStore: Sendable {
    var capabilities: RemoteCapabilities { get }

    /// Checks that the server answers and the credentials work.
    func validate() async throws

    /// Lists a folder's direct children.
    func list(_ directory: RemotePath) async throws -> [RemoteEntry]

    /// Describes one item. Throws `RemoteError.notFound` when it doesn't exist.
    func stat(_ path: RemotePath) async throws -> RemoteEntry

    /// Downloads a file, or the byte range `range` of it, into `destination` (created or overwritten).
    /// With a range, bytes are written at their own offsets in `destination`.
    func download(_ path: RemotePath, to destination: URL, range: Range<Int64>?, progress: TransferProgress?) async throws

    /// Uploads a local file to `path`, replacing what's there, and returns the new entry.
    func upload(from source: URL, to path: RemotePath, progress: TransferProgress?) async throws -> RemoteEntry

    /// Creates a folder and returns it.
    func createDirectory(_ path: RemotePath) async throws -> RemoteEntry

    /// Moves or renames an item. Fails with `alreadyExists` rather than replacing something.
    func move(_ from: RemotePath, to: RemotePath, isDirectory: Bool) async throws -> RemoteEntry

    /// Deletes a file, or a folder and everything in it.
    func delete(_ path: RemotePath, isDirectory: Bool) async throws

    /// Space used and available, if the backend can tell.
    func spaceInfo() async throws -> SpaceInfo?

    /// Closes connections. The store can't be used afterwards.
    func close() async
}

public extension RemoteStore {
    func spaceInfo() async throws -> SpaceInfo? { nil }
    func close() async {}
}

/// Every failure a backend can report, in terms the sync engine and the person can act on.
public enum RemoteError: Error, Sendable, Equatable, CustomStringConvertible {
    case notFound
    case alreadyExists
    case notEmpty
    /// Wrong user name, password or key.
    case unauthorized
    /// Signed in, but not allowed to do this.
    case forbidden
    /// Server can't be reached (DNS, refused, no network, dropped connection).
    case unreachable(String)
    case timedOut
    /// The SFTP server's host key doesn't match the one trusted earlier.
    case hostKeyChanged(fingerprint: String)
    /// No host key is trusted for this SFTP server yet. Carries the key it showed (OpenSSH format). The connection
    /// was closed before signing in, so nothing secret was sent.
    case hostKeyUnknown(key: String)
    case insufficientSpace
    case invalidConfiguration(String)
    /// The server answered with an error we don't map more precisely.
    case server(status: Int, message: String)
    case protocolError(String)
    /// The local file changed while it was being uploaded.
    case localFileChanged
    /// The upload's checksum didn't match what the server stored.
    case checksumMismatch
    case cancelled

    /// Errors worth retrying on their own once the network is back.
    public var isTransient: Bool {
        switch self {
        case .unreachable, .timedOut, .localFileChanged: return true
        case .server(let status, _): return status >= 500 || status == 429
        default: return false
        }
    }

    /// One plain sentence for the menu bar panel.
    public var explanation: String {
        switch self {
        case .notFound: return "The item is no longer on the server."
        case .alreadyExists: return "Something with that name is already on the server."
        case .notEmpty: return "The folder isn't empty on the server."
        case .unauthorized: return "The server didn't accept the sign-in details. Check them in the connection."
        case .forbidden: return "The server says this account isn't allowed to do that."
        case .unreachable: return "Can't reach the server. Check the network or the address."
        case .timedOut: return "The server took too long to answer."
        case .hostKeyChanged: return "The server's identity changed since you last connected. Check it before trusting it again."
        case .hostKeyUnknown: return "This server's identity hasn't been confirmed yet. Open the connection and confirm it."
        case .insufficientSpace: return "The server is out of space."
        case .invalidConfiguration(let detail): return detail
        case .server(let status, _): return "The server reported an error (\(status))."
        case .protocolError: return "The server sent an answer Mountwell couldn't read."
        case .localFileChanged: return "The file changed while it was uploading. It will upload again."
        case .checksumMismatch: return "The uploaded copy didn't match. It will upload again."
        case .cancelled: return "Stopped."
        }
    }

    public var description: String {
        switch self {
        case .unreachable(let detail): return "unreachable(\(detail))"
        case .server(let status, let message): return "server(\(status), \(message.prefix(120)))"
        case .protocolError(let detail): return "protocolError(\(detail))"
        case .hostKeyChanged: return "hostKeyChanged"
        case .invalidConfiguration(let detail): return "invalidConfiguration(\(detail))"
        default: return code
        }
    }

    /// Short machine-readable code for status files.
    public var code: String {
        switch self {
        case .notFound: return "notFound"
        case .alreadyExists: return "alreadyExists"
        case .notEmpty: return "notEmpty"
        case .unauthorized: return "unauthorized"
        case .forbidden: return "forbidden"
        case .unreachable: return "unreachable"
        case .timedOut: return "timedOut"
        case .hostKeyChanged: return "hostKeyChanged"
        case .hostKeyUnknown: return "hostKeyUnknown"
        case .insufficientSpace: return "insufficientSpace"
        case .invalidConfiguration: return "invalidConfiguration"
        case .server: return "server"
        case .protocolError: return "protocolError"
        case .localFileChanged: return "localFileChanged"
        case .checksumMismatch: return "checksumMismatch"
        case .cancelled: return "cancelled"
        }
    }
}

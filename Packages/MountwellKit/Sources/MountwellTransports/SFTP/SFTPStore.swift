@preconcurrency import Citadel
import Crypto
import _CryptoExtras
import Foundation
import MountwellCore
import NIOCore
@preconcurrency import NIOSSH

/// SFTP servers (any SSH server with the SFTP subsystem, including a Mac's Remote Login).
public final class SFTPStore: RemoteStore, @unchecked Sendable {
    public let capabilities = RemoteCapabilities(cheapFolderMove: true, atomicRenameUpload: true, rangeReads: true, realFolders: true)

    private let connection: SFTPConnection
    private let rootFolder: String

    /// Chunk size per read or write request, and how many run at once.
    static let chunkSize = 64 * 1024
    static let pipelineDepth = 16

    /// - Parameter onHostKey: called with the server's key (OpenSSH format) when no key was trusted yet,
    ///   so the caller can save it. A different key than the trusted one fails with `hostKeyChanged`.
    public init(config: ConnectionConfig, secret: ConnectionSecret, onHostKey: (@Sendable (String) -> Void)? = nil) throws {
        let host = config.address.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !host.isEmpty else { throw RemoteError.invalidConfiguration("Enter the server's host name.") }
        let auth: SFTPConnection.Auth
        switch config.sftpAuth {
        case .password:
            guard let password = secret.password, !password.isEmpty else { throw RemoteError.invalidConfiguration("The password is missing.") }
            auth = .password(password)
        case .privateKey:
            guard let key = secret.privateKey, !key.isEmpty else { throw RemoteError.invalidConfiguration("The private key is missing.") }
            auth = .key(key, passphrase: secret.privateKeyPassphrase)
        }
        connection = SFTPConnection(host: host, port: config.port ?? 22, username: config.username, auth: auth,
                                    trustedHostKey: config.trustedHostKey, onHostKey: onHostKey)
        rootFolder = config.remoteFolder.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    // MARK: - Paths

    private func absolute(_ path: RemotePath) async throws -> String {
        let root = try await connection.resolvedRoot(rootFolder)
        if path.isRoot { return root }
        return (root == "/" ? "" : root) + path.string
    }

    // MARK: - RemoteStore

    public func validate() async throws {
        let root = try await absolute(.root)
        let attributes = try await connection.run { sftp in try await sftp.getAttributes(at: root) }
        guard Self.isDirectory(attributes) else { throw RemoteError.invalidConfiguration("The remote folder isn't a folder.") }
    }

    public func list(_ directory: RemotePath) async throws -> [RemoteEntry] {
        let dirPath = try await absolute(directory)
        let names = try await connection.run { sftp in try await sftp.listDirectory(atPath: dirPath) }
        var entries: [RemoteEntry] = []
        var symlinks: [String] = []
        for name in names {
            for component in name.components {
                let filename = component.filename
                guard filename != ".", filename != "..", RemotePath.isValidName(filename) else { continue }
                if Self.isSymlink(component.attributes) {
                    symlinks.append(filename)
                    continue
                }
                entries.append(Self.entry(directory.appending(filename), component.attributes))
            }
        }
        // Follow symbolic links; skip broken ones.
        for filename in symlinks {
            let childPath = directory.appending(filename)
            let target = try await absolute(childPath)
            if let attributes = try? await connection.run({ sftp in try await sftp.getAttributes(at: target) }) {
                entries.append(Self.entry(childPath, attributes))
            }
        }
        return entries.sorted { $0.path < $1.path }
    }

    public func stat(_ path: RemotePath) async throws -> RemoteEntry {
        let target = try await absolute(path)
        let attributes = try await connection.run { sftp in try await sftp.getAttributes(at: target) }
        return Self.entry(path, attributes)
    }

    public func download(_ path: RemotePath, to destination: URL, range: Range<Int64>?, progress: TransferProgress?) async throws {
        let source = try await absolute(path)
        let fm = FileManager.default
        let writeURL: URL
        if range == nil {
            writeURL = destination.deletingLastPathComponent().appendingPathComponent(".mw-\(UUID().uuidString)")
            fm.createFile(atPath: writeURL.path, contents: nil)
        } else {
            writeURL = destination
            if !fm.fileExists(atPath: writeURL.path) { fm.createFile(atPath: writeURL.path, contents: nil) }
        }
        let writer = try FileHandle(forWritingTo: writeURL)
        let writerBox = HandleBox(writer)
        do {
            try await connection.run { sftp in
                let file = try await sftp.openFile(filePath: source, flags: .read)
                do {
                    let start: Int64
                    let end: Int64
                    if let range {
                        start = range.lowerBound
                        end = range.upperBound
                    } else {
                        start = 0
                        end = Int64(try await file.readAttributes().size ?? 0)
                    }
                    try await Self.pipelinedRead(file: file, from: start, to: end, writer: writerBox, progress: progress)
                    try await file.close()
                } catch {
                    try? await file.close()
                    throw error
                }
            }
            try writer.close()
            if range == nil { try FileCopy.place(writeURL, at: destination) }
        } catch {
            try? writer.close()
            if range == nil { try? fm.removeItem(at: writeURL) }
            throw Self.map(error)
        }
    }

    /// Reads [start, end) with several requests in flight, writing each chunk at its offset.
    /// Reads past the size known at open (a file that grew) continue until the server reports the end.
    private static func pipelinedRead(file: SFTPFile, from start: Int64, to end: Int64, writer: HandleBox, progress: TransferProgress?) async throws {
        var next = start
        var done: Int64 = 0
        let chunk = Int64(chunkSize)
        try await withThrowingTaskGroup(of: (Int64, Int).self) { group in
            func schedule() {
                guard next < end else { return }
                let offset = next
                let length = UInt32(min(chunk, end - offset))
                next += Int64(length)
                group.addTask {
                    var buffer = try await file.read(from: UInt64(offset), length: length)
                    let count = buffer.readableBytes
                    if let bytes = buffer.readBytes(length: count) {
                        try writer.write(Data(bytes), at: offset)
                    }
                    return (offset, count)
                }
            }
            for _ in 0..<pipelineDepth { schedule() }
            while let (_, count) = try await group.next() {
                try Task.checkCancellation()
                done += Int64(count)
                progress?(done)
                schedule()
            }
        }
    }

    public func upload(from source: URL, to path: RemotePath, progress: TransferProgress?) async throws -> RemoteEntry {
        let localKey = try FileCopy.localKey(of: source)
        let size = try FileCopy.size(of: source)
        let finalPath = try await absolute(path)
        let parentPath = try await absolute(path.parent)
        // The temporary name depends on the local file version, so an interrupted upload resumes where it stopped.
        let digest = SHA256.hash(data: Data((path.string + localKey).utf8)).prefix(6).map { String(format: "%02x", $0) }.joined()
        let tempPath = (parentPath == "/" ? "" : parentPath) + "/.\(path.name.prefix(80)).mountwell-\(digest).part"

        let reader = try FileHandle(forReadingFrom: source)
        defer { try? reader.close() }
        let readerBox = HandleBox(reader)
        do {
            try await connection.run { sftp in
                var resumeFrom: Int64 = 0
                if let attributes = try? await sftp.getAttributes(at: tempPath), let existing = attributes.size, Int64(existing) <= size {
                    // Resume, but re-send the last chunk in case it was cut short.
                    resumeFrom = max(0, Int64(existing) - Int64(Self.chunkSize))
                    resumeFrom -= resumeFrom % Int64(Self.chunkSize)
                }
                let flags: SFTPOpenFileFlags = resumeFrom > 0 ? [.write] : [.write, .create, .truncate]
                let file = try await sftp.openFile(filePath: tempPath, flags: flags)
                do {
                    try await Self.pipelinedWrite(file: file, reader: readerBox, from: resumeFrom, size: size, progress: progress)
                    try await file.close()
                } catch {
                    try? await file.close()
                    throw error
                }
            }
            guard try FileCopy.localKey(of: source) == localKey else {
                try? await connection.run { sftp in try await sftp.remove(at: tempPath) }
                throw RemoteError.localFileChanged
            }
            try await replace(tempPath, over: finalPath)
            return try await stat(path)
        } catch {
            throw Self.map(error)
        }
    }

    private static func pipelinedWrite(file: SFTPFile, reader: HandleBox, from start: Int64, size: Int64, progress: TransferProgress?) async throws {
        var next = start
        var done = start
        progress?(done)
        let chunk = Int64(chunkSize)
        try await withThrowingTaskGroup(of: Int.self) { group in
            func schedule() throws {
                guard next < size else { return }
                let offset = next
                let length = Int(min(chunk, size - offset))
                next += Int64(length)
                let data = try reader.read(at: offset, length: length)
                guard data.count == length else { throw RemoteError.localFileChanged }
                group.addTask {
                    try await file.write(ByteBuffer(bytes: data), at: UInt64(offset))
                    return length
                }
            }
            for _ in 0..<pipelineDepth { try schedule() }
            while let count = try await group.next() {
                try Task.checkCancellation()
                done += Int64(count)
                progress?(done)
                try schedule()
            }
        }
    }

    /// Moves `temp` over `final`. SFTP version 3 can't rename over an existing file, so the old file is moved
    /// aside first and restored if anything fails.
    private func replace(_ temp: String, over final: String) async throws {
        try await connection.run { sftp in
            do {
                try await sftp.rename(at: temp, to: final)
                return
            } catch {
                // Probably exists: move the old one aside.
            }
            let aside = final + ".mountwell-old-\(UUID().uuidString.prefix(8))"
            try await sftp.rename(at: final, to: aside)
            do {
                try await sftp.rename(at: temp, to: final)
            } catch {
                try? await sftp.rename(at: aside, to: final)
                throw error
            }
            try? await sftp.remove(at: aside)
        }
    }

    public func createDirectory(_ path: RemotePath) async throws -> RemoteEntry {
        let target = try await absolute(path)
        do {
            try await connection.run { sftp in try await sftp.createDirectory(atPath: target) }
        } catch {
            if (try? await stat(path)) != nil { throw RemoteError.alreadyExists }
            throw Self.map(error)
        }
        return try await stat(path)
    }

    public func move(_ from: RemotePath, to: RemotePath, isDirectory: Bool) async throws -> RemoteEntry {
        let source = try await absolute(from)
        let destination = try await absolute(to)
        if (try? await stat(to)) != nil { throw RemoteError.alreadyExists }
        try await connection.run { sftp in try await sftp.rename(at: source, to: destination) }
        return try await stat(to)
    }

    public func delete(_ path: RemotePath, isDirectory: Bool) async throws {
        let target = try await absolute(path)
        if !isDirectory {
            do {
                try await connection.run { sftp in try await sftp.remove(at: target) }
            } catch {
                if case RemoteError.notFound = Self.map(error) { return }
                throw Self.map(error)
            }
            return
        }
        // Depth first: children, then the folder.
        let children = try await list(path)
        for child in children {
            try Task.checkCancellation()
            try await delete(child.path, isDirectory: child.isDirectory)
        }
        try await connection.run { sftp in try await sftp.rmdir(at: target) }
    }

    public func close() async {
        await connection.close()
    }

    // MARK: - Helpers

    static func isDirectory(_ attributes: SFTPFileAttributes) -> Bool {
        guard let mode = attributes.permissions else { return false }
        return mode & 0o170000 == 0o040000
    }

    static func isSymlink(_ attributes: SFTPFileAttributes) -> Bool {
        guard let mode = attributes.permissions else { return false }
        return mode & 0o170000 == 0o120000
    }

    static func entry(_ path: RemotePath, _ attributes: SFTPFileAttributes) -> RemoteEntry {
        let isDir = isDirectory(attributes)
        return RemoteEntry(path: path, isDirectory: isDir, size: isDir ? 0 : Int64(attributes.size ?? 0),
                           modified: attributes.accessModificationTime?.modificationTime)
    }

    static func map(_ error: Error) -> Error {
        if error is RemoteError { return error }
        if error is CancellationError { return RemoteError.cancelled }
        if let status = error as? SFTPMessage.Status { return map(status: status) }
        if let sftp = error as? SFTPError {
            switch sftp {
            case .errorStatus(let status): return map(status: status)
            case .connectionClosed, .missingResponse, .noResponseTarget: return RemoteError.unreachable("connection closed")
            default: return RemoteError.protocolError("sftp")
            }
        }
        if error is AuthenticationFailed { return RemoteError.unauthorized }
        if let client = error as? SSHClientError, case .allAuthenticationOptionsFailed = client { return RemoteError.unauthorized }
        if error is InvalidHostKey || error is HostKeyRejected { return RemoteError.hostKeyChanged(fingerprint: "") }
        if let io = error as? IOError {
            return RemoteError.unreachable("io \(io.errnoCode)")
        }
        if error is ChannelError { return RemoteError.unreachable("channel") }
        let text = String(describing: error)
        if text.contains("connect") || text.contains("Connect") || text.contains("timeout") || text.contains("Timeout") {
            return RemoteError.unreachable("connect")
        }
        return RemoteError.protocolError(String(describing: type(of: error)))
    }

    static func map(status: SFTPMessage.Status) -> RemoteError {
        switch status.errorCode {
        case .noSuchFile: return .notFound
        case .permissionDenied: return .forbidden
        case .noConnection, .connectionLost: return .unreachable("sftp status")
        case .eof: return .protocolError("unexpected end of file")
        default: return .server(status: Int(status.errorCode.rawValue), message: status.message)
        }
    }
}

/// Hands a non-Sendable value to a task that becomes its only user.
struct UncheckedBox<T>: @unchecked Sendable {
    let value: T
    init(_ value: T) { self.value = value }
}

/// A file handle used from concurrent tasks; reads and writes are positioned and serialised.
final class HandleBox: @unchecked Sendable {
    private let handle: FileHandle
    private let lock = NSLock()

    init(_ handle: FileHandle) { self.handle = handle }

    func write(_ data: Data, at offset: Int64) throws {
        lock.lock()
        defer { lock.unlock() }
        try handle.seek(toOffset: UInt64(offset))
        try handle.write(contentsOf: data)
    }

    func read(at offset: Int64, length: Int) throws -> Data {
        lock.lock()
        defer { lock.unlock() }
        try handle.seek(toOffset: UInt64(offset))
        return try handle.read(upToCount: length) ?? Data()
    }
}

/// One SSH connection with an SFTP channel, opened on first use and reopened after it drops.
actor SFTPConnection {
    enum Auth: Sendable {
        case password(String)
        case key(String, passphrase: String?)
    }

    let host: String
    let port: Int
    let username: String
    let auth: Auth
    let trustedHostKey: String?
    let onHostKey: (@Sendable (String) -> Void)?

    private var client: SSHClient?
    private var sftp: SFTPClient?
    private var root: String?
    private var connecting: Task<SFTPClient, Error>?

    init(host: String, port: Int, username: String, auth: Auth, trustedHostKey: String?, onHostKey: (@Sendable (String) -> Void)?) {
        self.host = host
        self.port = port
        self.username = username
        self.auth = auth
        self.trustedHostKey = trustedHostKey
        self.onHostKey = onHostKey
    }

    func resolvedRoot(_ folder: String) async throws -> String {
        if let root { return root }
        let client = try await sftpClient()
        let resolved: String
        do {
            resolved = try await client.getRealPath(atPath: folder.isEmpty ? "." : folder)
        } catch {
            throw SFTPStore.map(error)
        }
        root = resolved
        return resolved
    }

    /// Runs an SFTP operation, reconnecting once if the connection had dropped.
    func run<T: Sendable>(_ body: @escaping @Sendable (SFTPClient) async throws -> T) async throws -> T {
        let client = try await sftpClient()
        do {
            return try await body(client)
        } catch {
            let mapped = SFTPStore.map(error)
            if case RemoteError.unreachable = mapped {
                drop()
                let fresh = try await sftpClient()
                do { return try await body(fresh) } catch { throw SFTPStore.map(error) }
            }
            throw mapped
        }
    }

    private func drop() {
        let old = UncheckedBox((client, sftp))
        client = nil
        sftp = nil
        Task.detached {
            try? await old.value.1?.close()
            try? await old.value.0?.close()
        }
    }

    func close() async {
        try? await sftp?.close()
        try? await client?.close()
        sftp = nil
        client = nil
    }

    private func sftpClient() async throws -> SFTPClient {
        if let sftp, client?.isConnected == true { return sftp }
        if let connecting { return try await connecting.value }
        let task = Task { try await self.connect() }
        connecting = task
        defer { connecting = nil }
        return try await task.value
    }

    private func connect() async throws -> SFTPClient {
        let method: SSHAuthenticationMethod
        switch auth {
        case .password(let password):
            method = .passwordBased(username: username, password: password)
        case .key(let text, let passphrase):
            method = try Self.keyMethod(username: username, key: text, passphrase: passphrase)
        }
        let validator = HostKeyCheck(trusted: trustedHostKey, onNewKey: onHostKey)
        do {
            let client = try await SSHClient.connect(
                host: host, port: port, authenticationMethod: method,
                hostKeyValidator: .custom(validator), reconnect: .never, connectTimeout: .seconds(20)
            )
            let sftp = try await client.openSFTP()
            self.client = client
            self.sftp = sftp
            return sftp
        } catch {
            if let mismatch = validator.mismatchFingerprint { throw RemoteError.hostKeyChanged(fingerprint: mismatch) }
            throw SFTPStore.map(error)
        }
    }

    static func keyMethod(username: String, key: String, passphrase: String?) throws -> SSHAuthenticationMethod {
        let decryption = passphrase.flatMap { $0.isEmpty ? nil : Data($0.utf8) }
        if let ed = try? Curve25519.Signing.PrivateKey(sshEd25519: key, decryptionKey: decryption) {
            return .ed25519(username: username, privateKey: ed)
        }
        if let rsa = try? Insecure.RSA.PrivateKey(sshRsa: key, decryptionKey: decryption) {
            return .rsa(username: username, privateKey: rsa)
        }
        throw RemoteError.invalidConfiguration("Mountwell can't read that private key. Use an OpenSSH Ed25519 or RSA key, and check the passphrase.")
    }
}

struct HostKeyRejected: Error {}

/// Trust on first use: no trusted key yet means "accept and report it"; otherwise the key must match.
final class HostKeyCheck: NIOSSHClientServerAuthenticationDelegate, @unchecked Sendable {
    let trusted: String?
    let onNewKey: (@Sendable (String) -> Void)?
    private(set) var mismatchFingerprint: String?

    init(trusted: String?, onNewKey: (@Sendable (String) -> Void)?) {
        self.trusted = trusted
        self.onNewKey = onNewKey
    }

    func validateHostKey(hostKey: NIOSSHPublicKey, validationCompletePromise: EventLoopPromise<Void>) {
        let presented = String(openSSHPublicKey: hostKey)
        if let trusted, !trusted.isEmpty {
            if Self.normalized(trusted) == Self.normalized(presented) {
                validationCompletePromise.succeed(())
            } else {
                mismatchFingerprint = Self.fingerprint(presented)
                validationCompletePromise.fail(HostKeyRejected())
            }
        } else {
            onNewKey?(presented)
            validationCompletePromise.succeed(())
        }
    }

    /// Algorithm and key data, without any trailing comment.
    static func normalized(_ key: String) -> String {
        key.split(separator: " ").prefix(2).joined(separator: " ")
    }

    /// `SHA256:…` like `ssh-keygen -l`.
    static func fingerprint(_ openSSHKey: String) -> String {
        let parts = openSSHKey.split(separator: " ")
        guard parts.count >= 2, let blob = Data(base64Encoded: String(parts[1])) else { return "" }
        let digest = Data(SHA256.hash(data: blob)).base64EncodedString().replacingOccurrences(of: "=", with: "")
        return "SHA256:" + digest
    }
}

public enum SSHHostKeyInfo {
    /// The `SHA256:…` fingerprint of an OpenSSH public key line, as `ssh-keygen -l` shows it.
    public static func fingerprint(of openSSHKey: String) -> String { HostKeyCheck.fingerprint(openSSHKey) }
}

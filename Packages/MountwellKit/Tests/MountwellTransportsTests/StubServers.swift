import Citadel
import Crypto
import Darwin
import Foundation
import NIO
import NIOSSH

/// A loopback TCP server for answers a real server wouldn't give. `handler` gets each connection's socket on its own thread.
final class StubTCPServer: @unchecked Sendable {
    let port: Int
    private let listener: Int32

    init(handler: @escaping @Sendable (Int32) -> Void) throws {
        let fd = socket(AF_INET, SOCK_STREAM, 0)
        var addr = sockaddr_in()
        addr.sin_family = sa_family_t(AF_INET)
        addr.sin_addr.s_addr = inet_addr("127.0.0.1")
        var length = socklen_t(MemoryLayout<sockaddr_in>.size)
        let bound = withUnsafeMutablePointer(to: &addr) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { p in
                bind(fd, p, length) == 0 && listen(fd, 16) == 0 && getsockname(fd, p, &length) == 0
            }
        }
        guard bound else { close(fd); throw POSIXError(.EADDRINUSE) }
        listener = fd
        port = Int(UInt16(bigEndian: addr.sin_port))
        Thread.detachNewThread {
            while true {
                let client = accept(fd, nil, nil)
                if client < 0 { return }
                var on: Int32 = 1
                setsockopt(client, SOL_SOCKET, SO_NOSIGPIPE, &on, socklen_t(MemoryLayout<Int32>.size))
                var timeout = timeval(tv_sec: 5, tv_usec: 0)
                setsockopt(client, SOL_SOCKET, SO_RCVTIMEO, &timeout, socklen_t(MemoryLayout<timeval>.size))
                Thread.detachNewThread {
                    handler(client)
                    close(client)
                }
            }
        }
    }

    func stop() { close(listener) }

    static func send(_ fd: Int32, _ data: Data) {
        data.withUnsafeBytes { raw in
            var sent = 0
            while sent < raw.count {
                let n = Darwin.send(fd, raw.baseAddress! + sent, raw.count - sent, 0)
                if n <= 0 { return }
                sent += n
            }
        }
    }

    static func read(_ fd: Int32, exactly count: Int) -> Data? {
        var out = Data()
        var buffer = [UInt8](repeating: 0, count: 4096)
        while out.count < count {
            let n = recv(fd, &buffer, min(buffer.count, count - out.count), 0)
            if n <= 0 { return nil }
            out.append(contentsOf: buffer[0..<n])
        }
        return out
    }

    /// Reads up to and including `end`.
    static func read(_ fd: Int32, until end: String) -> String? {
        var out = Data()
        while !out.suffix(end.utf8.count).elementsEqual(end.utf8) {
            guard let byte = read(fd, exactly: 1) else { return nil }
            out += byte
        }
        return String(decoding: out, as: UTF8.self)
    }

    /// An HTTP server; `respond` gets the request head and returns the raw response.
    static func http(_ respond: @escaping @Sendable (String) -> String) throws -> StubTCPServer {
        try StubTCPServer { fd in
            guard let head = read(fd, until: "\r\n\r\n") else { return }
            let length = head.lowercased().split(separator: "\r\n").first { $0.hasPrefix("content-length:") }
                .flatMap { Int($0.dropFirst(15).trimmingCharacters(in: .whitespaces)) } ?? 0
            if length > 0 { _ = read(fd, exactly: length) }
            send(fd, Data(respond(head).utf8))
        }
    }

    static func response(_ status: String, headers: [String] = [], body: String = "") -> String {
        (["HTTP/1.1 \(status)", "Content-Length: \(body.utf8.count)", "Connection: close"] + headers).joined(separator: "\r\n") + "\r\n\r\n" + body
    }
}

/// An SSH server that answers the key exchange with an ECDSA signature whose `r` or `s` is far wider than the curve
/// (GHSA-998x-vgvp-xwpc). It needs no key: the client parses the signature before checking anything.
enum MaliciousKeyExchange {
    static func server(curve: String, r: Int, s: Int) throws -> StubTCPServer {
        try StubTCPServer { fd in
            StubTCPServer.send(fd, Data("SSH-2.0-Stub\r\n".utf8))
            var hello = Data([20]) + Data(repeating: 7, count: 16)
            for list in ["curve25519-sha256", "ecdsa-sha2-\(curve)", "aes256-gcm@openssh.com", "aes256-gcm@openssh.com",
                         "hmac-sha2-256", "hmac-sha2-256", "none", "none", "", ""] { hello += string(Data(list.utf8)) }
            hello += Data([0, 0, 0, 0, 0])
            StubTCPServer.send(fd, packet(hello))
            guard StubTCPServer.read(fd, until: "\n") != nil, readPacket(fd), readPacket(fd) else { return }

            let point: Data = switch curve {
            case "nistp256": P256.Signing.PrivateKey().publicKey.x963Representation
            case "nistp384": P384.Signing.PrivateKey().publicKey.x963Representation
            default: P521.Signing.PrivateKey().publicKey.x963Representation
            }
            let type = string(Data("ecdsa-sha2-\(curve)".utf8))
            let hostKey = type + string(Data(curve.utf8)) + string(point)
            let signature = type + string(string(Data(repeating: 0x41, count: r)) + string(Data(repeating: 0x42, count: s)))
            let share = Curve25519.KeyAgreement.PrivateKey().publicKey.rawRepresentation
            StubTCPServer.send(fd, packet(Data([31]) + string(hostKey) + string(share) + string(signature)))
            _ = StubTCPServer.read(fd, exactly: 1)
        }
    }

    private static func u32(_ n: Int) -> Data { withUnsafeBytes(of: UInt32(n).bigEndian) { Data($0) } }
    private static func string(_ data: Data) -> Data { u32(data.count) + data }

    private static func packet(_ payload: Data) -> Data {
        var padding = 8 - (payload.count + 5) % 8
        if padding < 4 { padding += 8 }
        return u32(payload.count + padding + 1) + Data([UInt8(padding)]) + payload + Data(count: padding)
    }

    private static func readPacket(_ fd: Int32) -> Bool {
        guard let head = StubTCPServer.read(fd, exactly: 4) else { return false }
        return StubTCPServer.read(fd, exactly: head.reduce(0) { $0 << 8 | Int($1) }) != nil
    }
}

/// An SFTP server in this process that hands out one file and can misbehave.
final class StubSFTPServer: SFTPDelegate, NIOSSHServerUserAuthenticationDelegate, @unchecked Sendable {
    struct Unsupported: Error {}
    let content: Data
    /// The most bytes returned for one read request, whatever the client asks for.
    let maximumRead: Int
    let reportedSize: UInt64
    let hostKey = Curve25519.Signing.PrivateKey()
    private let lock = NSLock()
    private var _passwords: [String] = []
    var passwords: [String] { lock.withLock { _passwords } }
    private var server: SSHServer?
    private(set) var port = 0

    init(content: Data, maximumRead: Int, reportedSize: UInt64? = nil) {
        self.content = content
        self.maximumRead = maximumRead
        self.reportedSize = reportedSize ?? UInt64(content.count)
    }

    var trustedKey: String { String(openSSHPublicKey: NIOSSHPrivateKey(ed25519Key: hostKey).publicKey) }

    func start() async throws {
        // Citadel doesn't report the port it was given, so find a free one first.
        let probe = try StubTCPServer { _ in }
        port = probe.port
        probe.stop()
        let server = try await SSHServer.host(host: "127.0.0.1", port: port, hostKeys: [NIOSSHPrivateKey(ed25519Key: hostKey)],
                                              authenticationDelegate: self)
        server.enableSFTP(withDelegate: self)
        self.server = server
    }

    func stop() async { try? await server?.close() }

    var supportedAuthenticationMethods: NIOSSHAvailableUserAuthenticationMethods { .password }
    func requestReceived(request: NIOSSHUserAuthenticationRequest, responsePromise: EventLoopPromise<NIOSSHUserAuthenticationOutcome>) {
        if case .password(let password) = request.request { lock.withLock { _passwords.append(password.password) } }
        responsePromise.succeed(.success)
    }

    private var attributes: SFTPFileAttributes {
        var a = SFTPFileAttributes(size: reportedSize)
        a.permissions = 0o100644
        return a
    }

    struct Handle: SFTPFileHandle {
        let server: StubSFTPServer
        func read(at offset: UInt64, length: UInt32) async throws -> ByteBuffer {
            let start = Int(min(offset, UInt64(server.content.count)))
            let end = min(server.content.count, start + min(Int(length), server.maximumRead))
            return ByteBuffer(bytes: server.content[start..<end])
        }
        func write(_ data: ByteBuffer, atOffset offset: UInt64) async throws -> SFTPStatusCode { .permissionDenied }
        func close() async throws -> SFTPStatusCode { .ok }
        func readFileAttributes() async throws -> SFTPFileAttributes { server.attributes }
        func setFileAttributes(to attributes: SFTPFileAttributes) async throws {}
    }

    func fileAttributes(atPath path: String, context: SSHContext) async throws -> SFTPFileAttributes { attributes }
    func openFile(_ filePath: String, withAttributes: SFTPFileAttributes, flags: SFTPOpenFileFlags, context: SSHContext) async throws -> SFTPFileHandle { Handle(server: self) }
    func removeFile(_ filePath: String, context: SSHContext) async throws -> SFTPStatusCode { .permissionDenied }
    func createDirectory(_ filePath: String, withAttributes: SFTPFileAttributes, context: SSHContext) async throws -> SFTPStatusCode { .permissionDenied }
    func removeDirectory(_ filePath: String, context: SSHContext) async throws -> SFTPStatusCode { .permissionDenied }
    func realPath(for canonicalUrl: String, context: SSHContext) async throws -> [SFTPPathComponent] {
        [SFTPPathComponent(filename: "/", longname: "/", attributes: .none)]
    }
    func openDirectory(atPath path: String, context: SSHContext) async throws -> SFTPDirectoryHandle { throw Unsupported() }
    func setFileAttributes(to attributes: SFTPFileAttributes, atPath path: String, context: SSHContext) async throws -> SFTPStatusCode { .permissionDenied }
    func addSymlink(linkPath: String, targetPath: String, context: SSHContext) async throws -> SFTPStatusCode { .permissionDenied }
    func readSymlink(atPath path: String, context: SSHContext) async throws -> [SFTPPathComponent] { throw Unsupported() }
    func rename(oldPath: String, newPath: String, flags: UInt32, context: SSHContext) async throws -> SFTPStatusCode { .permissionDenied }
}

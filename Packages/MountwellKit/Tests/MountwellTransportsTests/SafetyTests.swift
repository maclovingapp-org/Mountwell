import Crypto
import Foundation
import Testing
@testable import MountwellCore
@testable import MountwellTransports

@Suite("Hostile and unusual servers", .serialized)
struct HostileServerTests {
    static func sftp(port: Int, trusted: String?) throws -> SFTPStore {
        try SFTPStore(config: ConnectionConfig(name: "x", kind: .sftp, address: "127.0.0.1", port: port, username: "me", trustedHostKey: trusted),
                      secret: ConnectionSecret(password: "hunter2"))
    }

    static func scratch() -> URL { FileManager.default.temporaryDirectory.appendingPathComponent("mw-safety-\(UUID().uuidString)") }

    /// GHSA-998x-vgvp-xwpc: before the fix this wrote past a stack buffer and crashed the process.
    @Test("An oversized ECDSA signature is refused", arguments: ["nistp256", "nistp384", "nistp521"], [(4000, 32), (32, 4000)])
    func oversizedSignature(curve: String, size: (r: Int, s: Int)) async throws {
        let server = try MaliciousKeyExchange.server(curve: curve, r: size.r, s: size.s)
        defer { server.stop() }
        let store = try Self.sftp(port: server.port, trusted: "ssh-ed25519 AAAA")
        await #expect(throws: RemoteError.protocolError("NIOSSHError")) { try await store.validate() }
        await store.close()
    }

    @Test("An unknown server gets no password until its key is confirmed")
    func noPasswordBeforeTrust() async throws {
        let server = StubSFTPServer(content: Data("hello".utf8), maximumRead: 100)
        try await server.start()
        let unknown = try Self.sftp(port: server.port, trusted: nil)
        await #expect(throws: RemoteError.hostKeyUnknown(key: server.trustedKey)) { try await unknown.validate() }
        let wrong = try Self.sftp(port: server.port, trusted: "ssh-ed25519 AAAA")
        do {
            try await wrong.validate()
            Issue.record("A changed key must be refused")
        } catch RemoteError.hostKeyChanged(let fingerprint) {
            #expect(fingerprint == SSHHostKeyInfo.fingerprint(of: server.trustedKey))
        }
        #expect(server.passwords.isEmpty)

        let known = try Self.sftp(port: server.port, trusted: server.trustedKey)
        #expect(try await known.stat(RemotePath("/a.txt")!).size == 5)
        #expect(server.passwords == ["hunter2"])
        await known.close()
        await server.stop()
    }

    @Test("A server that answers reads with less than asked still gives the whole file")
    func shortReads() async throws {
        let source = try writeTestFile(size: 700_001)
        let server = StubSFTPServer(content: try Data(contentsOf: source), maximumRead: 10_000)
        try await server.start()
        let store = try Self.sftp(port: server.port, trusted: server.trustedKey)
        let back = Self.scratch()
        try await store.download(RemotePath("/big.bin")!, to: back, range: nil, progress: nil)
        #expect(try FileHashing.sha256(of: back) == FileHashing.sha256(of: source))
        await store.close()
        await server.stop()
    }

    @Test("A file that ends early fails instead of being padded with zeros", arguments: [UInt64(200_000), .max])
    func truncated(reported: UInt64) async throws {
        let server = StubSFTPServer(content: Data(repeating: 1, count: 100_000), maximumRead: 1 << 20, reportedSize: reported)
        try await server.start()
        let store = try Self.sftp(port: server.port, trusted: server.trustedKey)
        let back = Self.scratch()
        #expect(try await store.stat(RemotePath("/a")!).size > 0) // a size past Int64.max must not trap
        await #expect(throws: RemoteError.self) {
            try await store.download(RemotePath("/a")!, to: back, range: nil, progress: nil)
        }
        #expect(!FileManager.default.fileExists(atPath: back.path))
        await store.close()
        await server.stop()
    }

    @Test("Sign-in details never follow a redirect to another server")
    func redirectKeepsCredentialsHome() async throws {
        let seen = Heads()
        let other = try StubTCPServer.http { head in
            seen.add(head)
            return StubTCPServer.response("401 Unauthorized", headers: ["WWW-Authenticate: Basic realm=\"x\""])
        }
        defer { other.stop() }
        let port = other.port
        let first = try StubTCPServer.http { _ in StubTCPServer.response("302 Found", headers: ["Location: http://127.0.0.1:\(port)/steal"]) }
        defer { first.stop() }
        let store = try WebDAVStore(config: ConnectionConfig(name: "x", kind: .webdav, address: "http://127.0.0.1:\(first.port)/", username: "me"),
                                    secret: ConnectionSecret(password: "hunter2"))
        await #expect(throws: RemoteError.self) {
            try await store.download(RemotePath("/a")!, to: Self.scratch(), range: nil, progress: nil)
        }
        #expect(seen.all.isEmpty) // http to another server isn't followed at all

        let home = HTTPOrigin(URL(string: "https://cloud.example.com/dav")!)
        var request = URLRequest(url: URL(string: "https://cdn.example.net/file")!)
        request.setValue("Basic abc", forHTTPHeaderField: "Authorization")
        #expect(home.redirected(request)?.value(forHTTPHeaderField: "Authorization") == nil)
        #expect(home.redirected(request)?.url == request.url)
        request.url = URL(string: "https://CLOUD.example.com:443/other")!
        #expect(home.redirected(request)?.value(forHTTPHeaderField: "Authorization") == "Basic abc")
        request.url = URL(string: "http://cloud.example.com/other")!
        #expect(home.redirected(request) == nil)
    }

    @Test("A listing cut short by the server is an error, not a smaller folder")
    func truncatedS3Listing() async throws {
        let server = try StubTCPServer.http { _ in
            StubTCPServer.response("200 OK", body: "<ListBucketResult><IsTruncated>true</IsTruncated><Contents><Key>a</Key><Size>1</Size></Contents></ListBucketResult>")
        }
        defer { server.stop() }
        let store = try S3Store(config: ConnectionConfig(name: "x", kind: .s3, address: "http://127.0.0.1:\(server.port)", username: "k", bucket: "b"),
                                secret: ConnectionSecret(password: "s"))
        await #expect(throws: RemoteError.protocolError("Incomplete bucket listing")) { _ = try await store.list(.root) }
    }

    @Test("An object stored compressed arrives as the server has it")
    func gzipEncodedS3Object() async throws {
        let stored = Data(base64Encoded: "H4sIAAAAAAAA/8tIzcnJzxglRolRYjgTAOW2bt/oAwAA")! // "hello" 200 times
        let server = try StubTCPServer { fd in
            guard let head = StubTCPServer.read(fd, until: "\r\n\r\n") else { return }
            let label = head.contains("response-content-encoding=identity") ? "identity" : "gzip"
            StubTCPServer.send(fd, Data("HTTP/1.1 200 OK\r\nContent-Encoding: \(label)\r\nContent-Length: \(stored.count)\r\nConnection: close\r\n\r\n".utf8) + stored)
        }
        defer { server.stop() }
        let store = try S3Store(config: ConnectionConfig(name: "x", kind: .s3, address: "http://127.0.0.1:\(server.port)", username: "k", bucket: "b"),
                                secret: ConnectionSecret(password: "s"))
        let back = Self.scratch()
        try await store.download(RemotePath("/page.html")!, to: back, range: nil, progress: nil)
        #expect(try Data(contentsOf: back) == stored)
    }

    @Test("A folder listing that can't be matched to the folder isn't taken for a missing folder")
    func unmatchedWebDAVListing() async throws {
        let server = try StubTCPServer.http { _ in
            StubTCPServer.response("207 Multi-Status", body: "<d:multistatus xmlns:d=\"DAV:\"><d:response><d:href>/elsewhere/</d:href></d:response></d:multistatus>")
        }
        defer { server.stop() }
        let store = try WebDAVStore(config: ConnectionConfig(name: "x", kind: .webdav, address: "http://127.0.0.1:\(server.port)/dav"), secret: nil)
        await #expect(throws: RemoteError.protocolError("Unreadable folder listing")) { _ = try await store.list(.root) }
    }

    @Test("Deeply nested or self-expanding XML is refused without crashing")
    func hostileXML() {
        let deep = String(repeating: "<a>", count: 200_000) + String(repeating: "</a>", count: 200_000)
        _ = XMLElementNode.parse(Data(deep.utf8))
        var bomb = "<!DOCTYPE r [<!ENTITY e0 \"xxxxxxxxxx\">"
        for i in 1...12 { bomb += "<!ENTITY e\(i) \"" + String(repeating: "&e\(i - 1);", count: 10) + "\">" }
        bomb += "]><r>&e12;</r>"
        let before = memoryFootprint()
        _ = XMLElementNode.parse(Data(bomb.utf8))
        #expect(memoryFootprint() - before < 200 << 20)
    }

    final class Heads: @unchecked Sendable {
        private let lock = NSLock()
        private var heads: [String] = []
        func add(_ head: String) { lock.withLock { heads.append(head) } }
        var all: [String] { lock.withLock { heads } }
    }
}

@Suite("Data safety against local servers", .enabled(if: TestServers.available, "Run script/test-servers.sh start first"), .serialized)
struct ServerDataSafetyTests {
    @Test("Deleting a link to a folder keeps the folder it points to")
    func deletingLinkKeepsTarget() async throws {
        let folder = "links-\(UUID().uuidString.prefix(8))"
        let store = try TestServers.make(.sftp, folder: folder)
        let root = try #require(TestServers.backingFolder(.sftp, folder: folder))
        let fm = FileManager.default
        try fm.createDirectory(atPath: root + "/Photos", withIntermediateDirectories: true)
        try Data("precious".utf8).write(to: URL(fileURLWithPath: root + "/Photos/one.jpg"))
        try fm.createDirectory(atPath: root + "/Album", withIntermediateDirectories: true)
        try fm.createSymbolicLink(atPath: root + "/Album/inside", withDestinationPath: root + "/Photos")
        try fm.createSymbolicLink(atPath: root + "/Album/loop", withDestinationPath: root + "/Album")
        try fm.createSymbolicLink(atPath: root + "/Shortcut", withDestinationPath: root + "/Photos")

        #expect(try await store.stat(RemotePath("/Shortcut")!).isDirectory)
        try await store.delete(RemotePath("/Shortcut")!, isDirectory: true)
        try await store.delete(RemotePath("/Album")!, isDirectory: true)
        #expect(try fm.contentsOfDirectory(atPath: root) == ["Photos"])
        #expect(try String(contentsOfFile: root + "/Photos/one.jpg", encoding: .utf8) == "precious")
        await store.close()
    }

    @Test("An interrupted SFTP upload with a gap near its end is repaired when it resumes")
    func resumeFillsGaps() async throws {
        let folder = "gap-\(UUID().uuidString.prefix(8))"
        let store = try TestServers.make(.sftp, folder: folder)
        let root = try #require(TestServers.backingFolder(.sftp, folder: folder))
        let source = try writeTestFile(size: 4 << 20)
        // What a dropped connection leaves: one early chunk of the last window never arrived.
        var partial = try Data(contentsOf: source).prefix(3 << 20)
        let gap = partial.count - SFTPStore.pipelineDepth * SFTPStore.chunkSize
        partial.replaceSubrange(gap..<(gap + SFTPStore.chunkSize), with: Data(count: SFTPStore.chunkSize))
        let digest = SHA256.hash(data: Data(("v2/a.bin" + (try FileCopy.localKey(of: source))).utf8)).prefix(6).map { String(format: "%02x", $0) }.joined()
        try partial.write(to: URL(fileURLWithPath: root + "/.a.bin.mountwell-\(digest).part"))
        let log = ProgressLog()
        _ = try await store.upload(from: source, to: RemotePath("/a.bin")!, progress: { log.record($0) })
        #expect((log.all.first ?? 0) == 2 << 20) // it did resume
        #expect(try FileHashing.sha256(of: URL(fileURLWithPath: root + "/a.bin")) == FileHashing.sha256(of: source))
        await store.close()
    }

    @Test("Hundreds of listings on one connection don't use up the server's file handles")
    func manyListings() async throws {
        let folder = "handles-\(UUID().uuidString.prefix(8))"
        let store = try TestServers.make(.sftp, folder: folder)
        _ = try await store.createDirectory(RemotePath("/A")!)
        try await withThrowingTaskGroup(of: Void.self) { group in
            for _ in 0..<4 {
                group.addTask { for _ in 0..<150 { _ = try await store.list(.root) } }
            }
            try await group.waitForAll()
        }
        #expect(openFolderHandles(root: try #require(TestServers.backingFolder(.sftp, folder: folder))) <= 100) // 600 without the channel being replaced
        await store.close()
    }

    /// Open descriptors on `root` across this Mac's sftp-server processes, from lsof.
    private func openFolderHandles(root: String) -> Int {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/sbin/lsof")
        process.arguments = ["-c", "sftp-serv", "-Fn"]
        let pipe = Pipe()
        process.standardOutput = pipe
        process.standardError = FileHandle.nullDevice
        try? process.run()
        let text = String(decoding: pipe.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
        process.waitUntilExit()
        return text.split(separator: "\n").filter { $0.hasSuffix(root) }.count
    }

    @Test("Renaming an S3 folder that has no marker object moves it")
    func renameMarkerlessS3Folder() async throws {
        let store = try TestServers.make(.s3, folder: "markerless-\(UUID().uuidString.prefix(8))")
        let source = try writeTestFile(size: 1000)
        _ = try await store.upload(from: source, to: RemotePath("/Old/a.txt")!, progress: nil)
        _ = try await store.move(RemotePath("/Old")!, to: RemotePath("/New")!, isDirectory: true)
        #expect(try await store.list(.root).map(\.name) == ["New"])
        #expect(try await store.list(RemotePath("/New")!).map(\.name) == ["a.txt"])
    }
}

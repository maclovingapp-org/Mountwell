import CryptoKit
import Darwin
import Foundation
import Testing
@testable import MountwellCore
@testable import MountwellTransports

// MARK: - Pure tests

@Suite("SigV4")
struct SigV4Tests {
    // The worked examples in Amazon's S3 documentation ("Signature calculations for the Authorization
    // header: transferring payload in a single chunk").
    let signer = SigV4Signer(accessKey: "AKIAIOSFODNN7EXAMPLE", secretKey: "wJalrXUtnFEMI/K7MDENG/bPxRfiCYEXAMPLEKEY", region: "us-east-1")
    let date = Date(timeIntervalSince1970: 1_369_353_600) // 2013-05-24T00:00:00Z

    @Test func getObjectExample() {
        let result = signer.sign(method: "GET", host: "examplebucket.s3.amazonaws.com", encodedPath: "/test.txt", query: [],
                                 headers: ["Range": "bytes=0-9"], payloadHash: SigV4Signer.emptyPayloadHash, date: date)
        #expect(result.signature.signature == "f0e8bdb87c964420e857bd35b5d6ed310bd44f0170aba48dd91039c6036bdb41")
    }

    @Test func listObjectsExample() {
        let result = signer.sign(method: "GET", host: "examplebucket.s3.amazonaws.com", encodedPath: "/",
                                 query: [("max-keys", "2"), ("prefix", "J")], headers: [:],
                                 payloadHash: SigV4Signer.emptyPayloadHash, date: date)
        #expect(result.signature.signature == "34b48302e7b5fa45bde8084f4b7868a86f0a534bc59db6670ed5711ef69dc6f7")
    }

    @Test func encodesLikeS3() {
        #expect(SigV4Signer.encode("a b/c+d~é", keepSlash: true) == "a%20b/c%2Bd~%C3%A9")
        #expect(SigV4Signer.encode("a/b", keepSlash: false) == "a%2Fb")
    }
}

@Suite("WebDAV parsing")
struct WebDAVParsingTests {
    @Test func readsANextcloudListing() throws {
        let url = try #require(Bundle.module.url(forResource: "nextcloud-propfind", withExtension: "xml", subdirectory: "Fixtures"))
        let config = ConnectionConfig(name: "Cloud", kind: .webdav, address: "https://cloud.example.com/remote.php/dav/files/alex", username: "alex")
        let store = try WebDAVStore(config: config, secret: ConnectionSecret(password: "x"))
        let entries = try store.parseMultistatus(Data(contentsOf: url))
        #expect(entries.count == 3)
        #expect(entries[0].path.string == "/Projects" && entries[0].isDirectory)
        #expect(entries[1].path.string == "/Projects/Brief v2.pdf")
        #expect(entries[1].size == 48213 && entries[1].etag == "a1b2c3d4" && entries[1].serverID == "202")
        #expect(entries[1].modified == HTTPDate.parse("Thu, 12 Nov 2026 08:30:15 GMT"))
        #expect(entries[2].path.string == "/Projects/Café" && entries[2].isDirectory)
    }
}

// MARK: - Integration tests against local servers (script/test-servers.sh start)

struct TestServers {
    struct Env: Decodable {
        struct S3: Decodable { var endpoint: String; var access: String; var secret: String; var bucket: String; var control: String }
        struct DAV: Decodable { var url: String; var user: String; var password: String; var root: String }
        struct SFTP: Decodable { var host: String; var port: Int; var user: String; var keyFile: String; var hostKeyFile: String; var root: String }
        var s3: S3
        var webdav: DAV
        var sftp: SFTP
    }

    static let env: Env? = {
        let base = ProcessInfo.processInfo.environment["MOUNTWELL_TEST_SERVERS"]
            ?? (NSHomeDirectory() + "/Library/Caches/mountwell-test-servers")
        guard let data = try? Data(contentsOf: URL(fileURLWithPath: base + "/env.json")),
              let env = try? JSONDecoder().decode(Env.self, from: data) else { return nil }
        // Only when the servers actually answer.
        for port in [Int(URL(string: env.s3.endpoint)?.port ?? 0), URL(string: env.webdav.url)?.port ?? 0, env.sftp.port] {
            if !portOpen(port) { return nil }
        }
        return env
    }()

    static var available: Bool { env != nil }

    static func portOpen(_ port: Int) -> Bool {
        let fd = socket(AF_INET, SOCK_STREAM, 0)
        defer { close(fd) }
        var addr = sockaddr_in()
        addr.sin_family = sa_family_t(AF_INET)
        addr.sin_port = in_port_t(UInt16(port).bigEndian)
        addr.sin_addr.s_addr = inet_addr("127.0.0.1")
        let result = withUnsafePointer(to: &addr) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { connect(fd, $0, socklen_t(MemoryLayout<sockaddr_in>.size)) }
        }
        return result == 0
    }

    static func s3Config(prefix: String) -> (ConnectionConfig, ConnectionSecret) {
        let e = env!.s3
        return (ConnectionConfig(name: "S3", kind: .s3, address: e.endpoint, username: e.access, remoteFolder: prefix, bucket: e.bucket),
                ConnectionSecret(password: e.secret))
    }

    static func davConfig(folder: String) throws -> (ConnectionConfig, ConnectionSecret) {
        let e = env!.webdav
        try FileManager.default.createDirectory(atPath: e.root + "/" + folder, withIntermediateDirectories: true)
        return (ConnectionConfig(name: "DAV", kind: .webdav, address: e.url + folder + "/", username: e.user), ConnectionSecret(password: e.password))
    }

    static func sftpConfig(folder: String) throws -> (ConnectionConfig, ConnectionSecret) {
        let e = env!.sftp
        let root = e.root + "/" + folder
        try FileManager.default.createDirectory(atPath: root, withIntermediateDirectories: true)
        let hostKey = try String(contentsOfFile: e.hostKeyFile, encoding: .utf8).trimmingCharacters(in: .whitespacesAndNewlines)
        let key = try String(contentsOfFile: e.keyFile, encoding: .utf8)
        return (ConnectionConfig(name: "SFTP", kind: .sftp, address: e.host, port: e.port, username: e.user, remoteFolder: root,
                                 sftpAuth: .privateKey, trustedHostKey: hostKey),
                ConnectionSecret(privateKey: key))
    }

    static func make(_ kind: RemoteKind, folder: String, resume: UploadResumeStore? = nil) throws -> RemoteStore {
        let (config, secret): (ConnectionConfig, ConnectionSecret)
        switch kind {
        case .s3: (config, secret) = s3Config(prefix: folder)
        case .webdav: (config, secret) = try davConfig(folder: folder)
        case .sftp: (config, secret) = try sftpConfig(folder: folder)
        }
        return try StoreFactory.make(config: config, secret: secret, resumeStore: resume)
    }

    /// The local folder backing a WebDAV or SFTP test folder.
    static func backingFolder(_ kind: RemoteKind, folder: String) -> String? {
        switch kind {
        case .webdav: return env!.webdav.root + "/" + folder
        case .sftp: return env!.sftp.root + "/" + folder
        case .s3: return nil
        }
    }
}

func writeTestFile(size: Int, seed: UInt8 = 7) throws -> URL {
    let url = FileManager.default.temporaryDirectory.appendingPathComponent("mw-src-\(UUID().uuidString).bin")
    FileManager.default.createFile(atPath: url.path, contents: nil)
    let handle = try FileHandle(forWritingTo: url)
    defer { try? handle.close() }
    var remaining = size
    var counter: UInt32 = UInt32(seed)
    while remaining > 0 {
        let n = min(remaining, 1 << 20)
        var chunk = Data(count: n)
        chunk.withUnsafeMutableBytes { raw in
            let p = raw.bindMemory(to: UInt8.self)
            for i in 0..<n {
                counter = counter &* 1_664_525 &+ 1_013_904_223
                p[i] = UInt8(truncatingIfNeeded: counter >> 24)
            }
        }
        try handle.write(contentsOf: chunk)
        remaining -= n
    }
    return url
}

func memoryFootprint() -> Int64 {
    var info = task_vm_info_data_t()
    var count = mach_msg_type_number_t(MemoryLayout<task_vm_info_data_t>.size / MemoryLayout<natural_t>.size)
    let result = withUnsafeMutablePointer(to: &info) {
        $0.withMemoryRebound(to: integer_t.self, capacity: Int(count)) { task_info(mach_task_self_, task_flavor_t(TASK_VM_INFO), $0, &count) }
    }
    return result == KERN_SUCCESS ? Int64(info.phys_footprint) : 0
}

final class ProgressLog: @unchecked Sendable {
    private let lock = NSLock()
    private var values: [Int64] = []
    func record(_ v: Int64) { lock.lock(); values.append(v); lock.unlock() }
    var all: [Int64] { lock.lock(); defer { lock.unlock() }; return values }
}

@Suite("Backends against local servers", .enabled(if: TestServers.available, "Run script/test-servers.sh start first"), .serialized)
struct BackendIntegrationTests {
    static let kinds: [RemoteKind] = [.s3, .webdav, .sftp]

    @Test("Every operation works and nothing is lost", arguments: kinds)
    func fullWorkflow(kind: RemoteKind) async throws {
        let folder = "flow-\(UUID().uuidString.prefix(8))"
        let store = try TestServers.make(kind, folder: folder)
        defer { Task { await store.close() } }
        try await store.validate()

        // An error is not an empty folder: listing something missing throws.
        await #expect(throws: RemoteError.notFound) { _ = try await store.list(RemotePath("/no-such-folder")!) }

        let docs = try await store.createDirectory(RemotePath("/Docs")!)
        #expect(docs.isDirectory)
        await #expect(throws: RemoteError.alreadyExists) { _ = try await store.createDirectory(RemotePath("/Docs")!) }

        // Upload, list, stat, download, checksum.
        let source = try writeTestFile(size: 300_000)
        let uploaded = try await store.upload(from: source, to: RemotePath("/Docs/Report é.txt")!, progress: nil)
        #expect(uploaded.size == 300_000)
        let listing = try await store.list(RemotePath("/Docs")!)
        #expect(listing.map(\.name) == ["Report é.txt"])
        let back = FileManager.default.temporaryDirectory.appendingPathComponent("mw-back-\(UUID().uuidString)")
        try await store.download(RemotePath("/Docs/Report é.txt")!, to: back, range: nil, progress: nil)
        #expect(try FileHashing.sha256(of: back) == FileHashing.sha256(of: source))

        // Range download writes the bytes at their offsets.
        let partial = FileManager.default.temporaryDirectory.appendingPathComponent("mw-part-\(UUID().uuidString)")
        try await store.download(RemotePath("/Docs/Report é.txt")!, to: partial, range: 65_536..<131_072, progress: nil)
        let want = try FileHandle(forReadingFrom: source)
        try want.seek(toOffset: 65_536)
        let expected = try want.read(upToCount: 65_536)
        let got = try FileHandle(forReadingFrom: partial)
        try got.seek(toOffset: 65_536)
        #expect(try got.read(upToCount: 65_536) == expected)

        // Edit in place: overwrite and get a new version; the old content is gone, the new matches.
        let edited = try writeTestFile(size: 120_000, seed: 9)
        let second = try await store.upload(from: edited, to: RemotePath("/Docs/Report é.txt")!, progress: nil)
        #expect(second.contentToken != uploaded.contentToken || kind == .sftp)
        try await store.download(RemotePath("/Docs/Report é.txt")!, to: back, range: nil, progress: nil)
        #expect(try FileHashing.sha256(of: back) == FileHashing.sha256(of: edited))
        // No temporary upload files are left behind.
        #expect(try await store.list(RemotePath("/Docs")!).map(\.name) == ["Report é.txt"])

        // Rename a file, refuse to rename over something.
        _ = try await store.upload(from: source, to: RemotePath("/Docs/other.bin")!, progress: nil)
        await #expect(throws: RemoteError.alreadyExists) {
            _ = try await store.move(RemotePath("/Docs/other.bin")!, to: RemotePath("/Docs/Report é.txt")!, isDirectory: false)
        }
        let renamed = try await store.move(RemotePath("/Docs/other.bin")!, to: RemotePath("/Docs/renamed.bin")!, isDirectory: false)
        #expect(renamed.size == 300_000)

        // Move a folder with contents.
        _ = try await store.createDirectory(RemotePath("/Docs/Sub")!)
        _ = try await store.upload(from: source, to: RemotePath("/Docs/Sub/deep.bin")!, progress: nil)
        _ = try await store.move(RemotePath("/Docs")!, to: RemotePath("/Archive")!, isDirectory: true)
        #expect(try await store.stat(RemotePath("/Archive/Sub/deep.bin")!).size == 300_000)
        await #expect(throws: RemoteError.notFound) { _ = try await store.stat(RemotePath("/Docs")!) }

        // Delete a file, then a folder with everything in it.
        try await store.delete(RemotePath("/Archive/renamed.bin")!, isDirectory: false)
        try await store.delete(RemotePath("/Archive")!, isDirectory: true)
        await #expect(throws: RemoteError.notFound) { _ = try await store.stat(RemotePath("/Archive")!) }
    }

    @Test("Large files stream without loading into memory", arguments: kinds)
    func largeFileStreams(kind: RemoteKind) async throws {
        let store = try TestServers.make(kind, folder: "large-\(UUID().uuidString.prefix(8))")
        defer { Task { await store.close() } }
        let size = 300 * 1024 * 1024
        let source = try writeTestFile(size: size)
        defer { try? FileManager.default.removeItem(at: source) }
        let before = memoryFootprint()
        var peak = before
        let log = ProgressLog()
        let entry = try await store.upload(from: source, to: RemotePath("/big.bin")!, progress: { log.record($0) })
        peak = max(peak, memoryFootprint())
        #expect(entry.size == Int64(size))
        #expect(log.all.last == Int64(size))
        let back = FileManager.default.temporaryDirectory.appendingPathComponent("mw-big-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: back) }
        try await store.download(RemotePath("/big.bin")!, to: back, range: nil, progress: nil)
        peak = max(peak, memoryFootprint())
        #expect(try FileHashing.sha256(of: back) == FileHashing.sha256(of: source))
        let grew = peak - before
        print("[\(kind)] 300 MB round trip; memory grew by \(grew / 1_048_576) MB")
        #expect(grew < 150 * 1024 * 1024)
        try await store.delete(RemotePath("/big.bin")!, isDirectory: false)
    }

    @Test("A folder of 10,000 items lists", arguments: [RemoteKind.webdav, .sftp])
    func tenThousand(kind: RemoteKind) async throws {
        let folder = "many-\(UUID().uuidString.prefix(8))"
        let store = try TestServers.make(kind, folder: folder)
        defer { Task { await store.close() } }
        let backing = try #require(TestServers.backingFolder(kind, folder: folder)) + "/Many"
        try FileManager.default.createDirectory(atPath: backing, withIntermediateDirectories: true)
        for i in 0..<10_000 {
            FileManager.default.createFile(atPath: backing + String(format: "/file-%05d.txt", i), contents: Data("x".utf8))
        }
        let clock = ContinuousClock()
        var entries: [RemoteEntry] = []
        let elapsed = try await clock.measure { entries = try await store.list(RemotePath("/Many")!) }
        print("[\(kind)] listed 10,000 items in \(elapsed)")
        #expect(entries.count == 10_000)
        try? FileManager.default.removeItem(atPath: backing)
    }

    @Test("S3 listing pages through 2,500 objects")
    func s3Paging() async throws {
        let store = try TestServers.make(.s3, folder: "paging-\(UUID().uuidString.prefix(8)))")
        let tiny = try writeTestFile(size: 1)
        try await withThrowingTaskGroup(of: Void.self) { group in
            for batch in 0..<10 {
                group.addTask {
                    for i in stride(from: batch, to: 2_500, by: 10) {
                        _ = try await store.upload(from: tiny, to: RemotePath(String(format: "/Many/f-%05d", i))!, progress: nil)
                    }
                }
            }
            try await group.waitForAll()
        }
        let entries = try await store.list(RemotePath("/Many")!)
        #expect(entries.count == 2_500)
        let top = try await store.list(.root)
        #expect(top.map(\.name) == ["Many"])
    }

    @Test("An S3 upload interrupted mid-way resumes from the parts already sent")
    func s3ResumesAfterNetworkDrop() async throws {
        let dbURL = FileManager.default.temporaryDirectory.appendingPathComponent("mw-resume-\(UUID().uuidString).sqlite")
        let db = try ItemDatabase(url: dbURL)
        let store = try #require(try TestServers.make(.s3, folder: "resume-\(UUID().uuidString.prefix(8))", resume: db) as? S3Store)
        store.singlePutLimit = 1024 * 1024
        store.minimumPartSize = 1024 * 1024
        let source = try writeTestFile(size: 5 * 1024 * 1024 + 123)
        // Let two part uploads through, then drop the connection 100 KB into the third.
        let control = URL(string: TestServers.env!.s3.control + "/fail-after?bytes=100000&skip=2")!
        _ = try await URLSession.shared.data(from: control)
        await #expect(throws: RemoteError.self) {
            _ = try await store.upload(from: source, to: RemotePath("/movie.mov")!, progress: nil)
        }
        #expect(try db.uploadSession(for: RemotePath("/movie.mov")!)?.parts.count == 2)
        let log = ProgressLog()
        let entry = try await store.upload(from: source, to: RemotePath("/movie.mov")!, progress: { log.record($0) })
        #expect(entry.size == 5 * 1024 * 1024 + 123)
        #expect((log.all.first ?? 0) >= 2 * 1024 * 1024) // resumed, didn't start over
        #expect(try db.uploadSession(for: RemotePath("/movie.mov")!) == nil)
        let back = FileManager.default.temporaryDirectory.appendingPathComponent("mw-mov-\(UUID().uuidString)")
        try await store.download(RemotePath("/movie.mov")!, to: back, range: nil, progress: nil)
        #expect(try FileHashing.sha256(of: back) == FileHashing.sha256(of: source))
    }

    @Test("Wrong credentials are reported as such", arguments: kinds)
    func wrongCredentials(kind: RemoteKind) async throws {
        var store: RemoteStore
        switch kind {
        case .s3:
            let (config, _) = TestServers.s3Config(prefix: "")
            store = try StoreFactory.make(config: config, secret: ConnectionSecret(password: "wrong"))
        case .webdav:
            let (config, _) = try TestServers.davConfig(folder: "auth")
            store = try StoreFactory.make(config: config, secret: ConnectionSecret(password: "wrong"))
        case .sftp:
            var (config, _) = try TestServers.sftpConfig(folder: "auth")
            config.sftpAuth = .privateKey
            let other = try String(contentsOfFile: TestServers.env!.sftp.hostKeyFile.replacingOccurrences(of: ".pub", with: ""), encoding: .utf8)
            store = try StoreFactory.make(config: config, secret: ConnectionSecret(privateKey: other))
        }
        await #expect(throws: RemoteError.unauthorized) { try await store.validate() }
        await store.close()
    }

    @Test("SFTP refuses a server whose host key changed, and reports a new one on first use")
    func sftpHostKeyTrust() async throws {
        var (config, secret) = try TestServers.sftpConfig(folder: "hostkey")
        config.trustedHostKey = "ssh-ed25519 AAAAC3NzaC1lZDI1NTE5AAAAIBn5mT0pXb8U0V3t1Z2J5U3mZ2YxZkN1aWdQY2t5b2Z5aW5n"
        let pinned = try StoreFactory.make(config: config, secret: secret)
        await #expect(throws: RemoteError.self) { try await pinned.validate() }
        config.trustedHostKey = nil
        let fresh = try StoreFactory.make(config: config, secret: secret)
        do {
            try await fresh.validate()
            Issue.record("An unknown server must be confirmed first")
        } catch RemoteError.hostKeyUnknown(let key) {
            #expect(HostKeyCheck.normalized(key) == HostKeyCheck.normalized(try String(contentsOfFile: TestServers.env!.sftp.hostKeyFile, encoding: .utf8)))
        }
        await fresh.close()
    }

    @Test("Unreachable servers are reported as unreachable, not as empty", arguments: kinds)
    func unreachable(kind: RemoteKind) async throws {
        let config: ConnectionConfig
        switch kind {
        case .s3: config = ConnectionConfig(name: "x", kind: .s3, address: "http://127.0.0.1:1", username: "a", bucket: "b")
        case .webdav: config = ConnectionConfig(name: "x", kind: .webdav, address: "http://127.0.0.1:1/", username: "a")
        case .sftp: config = ConnectionConfig(name: "x", kind: .sftp, address: "127.0.0.1", port: 1, username: "a", trustedHostKey: "x y")
        }
        let store = try StoreFactory.make(config: config, secret: ConnectionSecret(password: "p"))
        do {
            _ = try await store.list(.root)
            Issue.record("Listing an unreachable server must throw")
        } catch let error as RemoteError {
            guard case .unreachable = error else { Issue.record("Got \(error)"); return }
        }
    }
}

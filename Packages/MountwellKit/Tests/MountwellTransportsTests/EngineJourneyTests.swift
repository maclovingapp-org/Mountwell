import Foundation
import Testing
@testable import MountwellCore
@testable import MountwellTransports

/// The acceptance journeys run through the same `ConnectionEngine` the File Provider extension calls, against
/// real local servers. Only the Finder side (the system calling the extension) is left for a person to check.
@Suite("Acceptance journeys through the sync engine", .enabled(if: TestServers.available, "Run script/test-servers.sh start first"), .serialized)
struct EngineJourneyTests {
    struct Rig {
        let engine: ConnectionEngine
        let store: RemoteStore
        let scratch: URL

        init(_ kind: RemoteKind) throws {
            let base = FileManager.default.temporaryDirectory.appendingPathComponent("mw-journey-\(UUID().uuidString)")
            scratch = base.appendingPathComponent("scratch")
            try FileManager.default.createDirectory(at: scratch, withIntermediateDirectories: true)
            let db = try ItemDatabase(url: base.appendingPathComponent("Items.sqlite"))
            store = try TestServers.make(kind, folder: "journey-\(UUID().uuidString.prefix(8))", resume: db)
            let id = UUID()
            engine = ConnectionEngine(connectionID: id, store: store, database: db,
                                      status: StatusReporter(id: id, board: nil), deviceName: "Test Mac", minimumRefreshInterval: 0)
        }

        func local(_ text: String) throws -> URL {
            let url = scratch.appendingPathComponent(UUID().uuidString)
            try Data(text.utf8).write(to: url)
            return url
        }

        func serverText(_ path: String) async throws -> String {
            let url = scratch.appendingPathComponent(UUID().uuidString)
            try await store.download(RemotePath(path)!, to: url, range: nil, progress: nil)
            return try String(contentsOf: url, encoding: .utf8)
        }

        func serverSHA(_ path: String) async throws -> String {
            let url = scratch.appendingPathComponent(UUID().uuidString)
            try await store.download(RemotePath(path)!, to: url, range: nil, progress: nil)
            return try FileHashing.sha256(of: url)
        }

        func record(_ path: String) throws -> ItemRecord {
            try #require(try engine.database.record(path: RemotePath(path)!))
        }
    }

    static let kinds: [RemoteKind] = [.s3, .webdav, .sftp]

    @Test("Journey 1 and 2: browse, open, edit in place, save; the server copy's checksum matches", arguments: kinds)
    func editInPlace(kind: RemoteKind) async throws {
        let rig = try Rig(kind)
        try await rig.engine.refresh(folderID: ItemRecord.rootID)
        let folder = try await rig.engine.create(parentID: ItemRecord.rootID, name: "Docs", isDirectory: true, contents: nil)
        let created = try await rig.engine.create(parentID: folder.record.id, name: "letter.txt", isDirectory: false, contents: try rig.local("Dear Sam,"))
        try await rig.engine.refresh(folderID: folder.record.id, force: true)
        #expect(try rig.engine.children(of: folder.record.id, after: nil, limit: 10).map(\.name) == ["letter.txt"])

        // Open: download.
        let opened = rig.scratch.appendingPathComponent("opened")
        let fetched = try await rig.engine.fetch(id: created.record.id, to: opened)
        #expect(try String(contentsOf: opened, encoding: .utf8) == "Dear Sam,")

        // Edit and save.
        let edited = try rig.local("Dear Sam,\nThe draft is attached.")
        let saved = try await rig.engine.modify(id: created.record.id, newName: nil, newParentID: nil, contents: edited,
                                                baseContentVersion: fetched.contentVersion)
        #expect(saved.conflictCopy == nil && !saved.needsFetch)
        #expect(try await rig.serverSHA("/Docs/letter.txt") == FileHashing.sha256(of: edited))

        // Rename and move keep the identity.
        let renamed = try await rig.engine.modify(id: created.record.id, newName: "Letter to Sam.txt", newParentID: ItemRecord.rootID,
                                                  contents: nil, baseContentVersion: saved.record.contentVersion)
        #expect(renamed.record.id == created.record.id)
        #expect(try await rig.serverText("/Letter to Sam.txt").hasPrefix("Dear Sam"))

        // Delete through the engine.
        try await rig.engine.delete(id: renamed.record.id, baseContentVersion: renamed.record.contentVersion, recursive: false)
        try await rig.engine.delete(id: folder.record.id, baseContentVersion: nil, recursive: true)
        await #expect(throws: RemoteError.notFound) { _ = try await rig.store.stat(RemotePath("/Docs")!) }
    }

    @Test("Journey 4: the same file changed on both sides gives two files", arguments: kinds)
    func conflict(kind: RemoteKind) async throws {
        let rig = try Rig(kind)
        try await rig.engine.refresh(folderID: ItemRecord.rootID)
        let created = try await rig.engine.create(parentID: ItemRecord.rootID, name: "plan.md", isDirectory: false, contents: try rig.local("v1"))
        let base = created.record.contentVersion
        // Someone else changes it on the server (after a pause, so even second-resolution servers see a new time).
        try await Task.sleep(for: .milliseconds(1100))
        _ = try await rig.store.upload(from: try rig.local("changed on the server by a colleague"), to: RemotePath("/plan.md")!, progress: nil)
        // This Mac saves its own edit, based on v1.
        let result = try await rig.engine.modify(id: created.record.id, newName: nil, newParentID: nil,
                                                 contents: try rig.local("changed on this Mac"), baseContentVersion: base)
        #expect(result.needsFetch)
        let copy = try #require(result.conflictCopy)
        #expect(try await rig.serverText("/plan.md") == "changed on the server by a colleague")
        #expect(try await rig.serverText("/" + copy.name) == "changed on this Mac")
        let names = try await rig.store.list(.root).map(\.name)
        #expect(names.count == 2)
    }

    @Test("Journey 5: a folder seen before still lists offline; Keep Downloaded survives eviction", arguments: kinds)
    func offlineAndPinning(kind: RemoteKind) async throws {
        let rig = try Rig(kind)
        try await rig.engine.refresh(folderID: ItemRecord.rootID)
        let trip = try await rig.engine.create(parentID: ItemRecord.rootID, name: "Trip", isDirectory: true, contents: nil)
        let photo = try await rig.engine.create(parentID: trip.record.id, name: "photo.jpg", isDirectory: false, contents: try rig.local(String(repeating: "j", count: 4000)))
        let loose = try await rig.engine.create(parentID: ItemRecord.rootID, name: "loose.bin", isDirectory: false, contents: try rig.local(String(repeating: "l", count: 4000)))
        try await rig.engine.refresh(folderID: trip.record.id, force: true)

        try rig.engine.setPinned(ids: [trip.record.id], pinned: true)
        try rig.engine.database.replaceMaterialized(with: [photo.record.id, loose.record.id])
        #expect(rig.engine.evictionPlan(limit: 1000).map(\.id) == [loose.record.id])

        // The same engine and database with a server that can't be reached.
        let offline = ConnectionEngine(connectionID: rig.engine.connectionID, store: UnreachableStore(), database: rig.engine.database,
                                       status: StatusReporter(id: rig.engine.connectionID, board: nil), deviceName: "Test Mac", minimumRefreshInterval: 0)
        let outcome = try await offline.refresh(folderID: trip.record.id, force: true)
        guard case .servedFromCache = outcome else { Issue.record("Expected cached listing"); return }
        #expect(try offline.children(of: trip.record.id, after: nil, limit: 10).map(\.name) == ["photo.jpg"])
        // Nothing was removed from the record because the listing failed.
        #expect(try rig.engine.database.record(id: photo.record.id) != nil)

        // Unpin: now it's evictable.
        try rig.engine.setPinned(ids: [trip.record.id], pinned: false)
        #expect(Set(rig.engine.evictionPlan(limit: 0).map(\.id)) == [photo.record.id, loose.record.id])
    }

    @Test("Journey 3: a large upload interrupted by the network recovers (S3 resumes from the parts it sent)")
    func largeUploadRecovers() async throws {
        let rig = try Rig(.s3)
        let s3 = try #require(rig.store as? S3Store)
        s3.singlePutLimit = 8 * 1024 * 1024
        s3.minimumPartSize = 8 * 1024 * 1024
        try await rig.engine.refresh(folderID: ItemRecord.rootID)
        let source = try writeTestFile(size: 200 * 1024 * 1024 + 7)
        defer { try? FileManager.default.removeItem(at: source) }
        _ = try await URLSession.shared.data(from: URL(string: TestServers.env!.s3.control + "/fail-after?bytes=3000000&skip=6")!)
        do {
            _ = try await rig.engine.create(parentID: ItemRecord.rootID, name: "render.mov", isDirectory: false, contents: source)
            Issue.record("The simulated network drop should fail the first attempt")
        } catch EngineError.remote(let error) {
            #expect(error.isTransient || { if case .unreachable = error { return true }; return false }())
        }
        #expect(await rig.engine.status.current.state == .blocked)
        // The system retries: it resumes, and the status clears.
        let log = ProgressLog()
        let retried = try await rig.engine.create(parentID: ItemRecord.rootID, name: "render.mov", isDirectory: false, contents: source) {
            log.record($0)
        }
        #expect((log.all.first ?? 0) >= 6 * 8 * 1024 * 1024)
        #expect(retried.record.size == 200 * 1024 * 1024 + 7)
        #expect(try await rig.serverSHA("/render.mov") == FileHashing.sha256(of: source))
        #expect(await rig.engine.status.current.state == .clear)
    }
}

/// A server that never answers.
struct UnreachableStore: RemoteStore {
    var capabilities: RemoteCapabilities { RemoteCapabilities(cheapFolderMove: true, atomicRenameUpload: true, rangeReads: true, realFolders: true) }
    func validate() async throws { throw RemoteError.unreachable("test") }
    func list(_ directory: RemotePath) async throws -> [RemoteEntry] { throw RemoteError.unreachable("test") }
    func stat(_ path: RemotePath) async throws -> RemoteEntry { throw RemoteError.unreachable("test") }
    func download(_ path: RemotePath, to destination: URL, range: Range<Int64>?, progress: TransferProgress?) async throws { throw RemoteError.unreachable("test") }
    func upload(from source: URL, to path: RemotePath, progress: TransferProgress?) async throws -> RemoteEntry { throw RemoteError.unreachable("test") }
    func createDirectory(_ path: RemotePath) async throws -> RemoteEntry { throw RemoteError.unreachable("test") }
    func move(_ from: RemotePath, to: RemotePath, isDirectory: Bool) async throws -> RemoteEntry { throw RemoteError.unreachable("test") }
    func delete(_ path: RemotePath, isDirectory: Bool) async throws { throw RemoteError.unreachable("test") }
}

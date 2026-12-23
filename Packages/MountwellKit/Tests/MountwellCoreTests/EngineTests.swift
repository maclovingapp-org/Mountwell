import Foundation
import Testing
@testable import MountwellCore

/// The sync engine against a local-folder "server": the acceptance journeys that don't need Finder.
@Suite("Connection engine")
struct EngineTests {
    struct Rig {
        let server: URL
        let store: LocalFolderStore
        let engine: ConnectionEngine
        let scratch: URL

        init() throws {
            let base = tempDirectory()
            server = base.appendingPathComponent("server")
            scratch = base.appendingPathComponent("scratch")
            try FileManager.default.createDirectory(at: scratch, withIntermediateDirectories: true)
            store = LocalFolderStore(root: server)
            let db = try ItemDatabase(url: base.appendingPathComponent("Items.sqlite"))
            let id = UUID()
            engine = ConnectionEngine(connectionID: id, store: store, database: db,
                                      status: StatusReporter(id: id, board: StatusBoard(container: SharedContainer(root: base))),
                                      deviceName: "Test Mac", minimumRefreshInterval: 0)
        }

        func serverWrite(_ path: String, _ text: String) throws {
            let url = server.appendingPathComponent(path)
            try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            try Data(text.utf8).write(to: url)
            // Make sure the modification time moves even within one second.
            try FileManager.default.setAttributes([.modificationDate: Date().addingTimeInterval(Double.random(in: 1...100))], ofItemAtPath: url.path)
        }

        func serverRead(_ path: String) throws -> String {
            try String(contentsOf: server.appendingPathComponent(path), encoding: .utf8)
        }

        func local(_ text: String) throws -> URL {
            let url = scratch.appendingPathComponent(UUID().uuidString)
            try Data(text.utf8).write(to: url)
            return url
        }

        func record(_ path: String) throws -> ItemRecord {
            try #require(try engine.database.record(path: RemotePath(path)!))
        }
    }

    @Test("Journey 2: edit in place; the server copy changes and its checksum matches")
    func editInPlace() async throws {
        let rig = try Rig()
        try rig.serverWrite("notes.txt", "first draft")
        try await rig.engine.refresh(folderID: ItemRecord.rootID)
        let rec = try rig.record("/notes.txt")
        let downloaded = rig.scratch.appendingPathComponent("dl")
        _ = try await rig.engine.fetch(id: rec.id, to: downloaded)
        #expect(try String(contentsOf: downloaded, encoding: .utf8) == "first draft")

        let edited = try rig.local("second draft, edited in TextEdit")
        let result = try await rig.engine.modify(id: rec.id, newName: nil, newParentID: nil, contents: edited, baseContentVersion: rec.contentVersion)
        #expect(!result.needsFetch && result.conflictCopy == nil)
        #expect(result.record.id == rec.id)
        #expect(try rig.serverRead("notes.txt") == "second draft, edited in TextEdit")
    }

    @Test("Journey 4: the same file changed on both sides gives two files, not one loss")
    func conflictKeepsBoth() async throws {
        let rig = try Rig()
        try rig.serverWrite("plan.md", "v1")
        try await rig.engine.refresh(folderID: ItemRecord.rootID)
        let base = try rig.record("/plan.md")

        try rig.serverWrite("plan.md", "changed on the server")
        let local = try rig.local("changed on this Mac")
        let result = try await rig.engine.modify(id: base.id, newName: nil, newParentID: nil, contents: local, baseContentVersion: base.contentVersion)

        #expect(result.needsFetch)
        let copy = try #require(result.conflictCopy)
        #expect(copy.name.hasPrefix("plan (conflict from Test Mac, "))
        #expect(copy.name.hasSuffix(").md"))
        #expect(try rig.serverRead("plan.md") == "changed on the server")
        #expect(try rig.serverRead(copy.name) == "changed on this Mac")
        #expect(result.record.id == base.id)
    }

    @Test("Both sides created the same name: keep both")
    func createCollisionKeepsBoth() async throws {
        let rig = try Rig()
        try await rig.engine.refresh(folderID: ItemRecord.rootID)
        try rig.serverWrite("todo.txt", "server's")
        let result = try await rig.engine.create(parentID: ItemRecord.rootID, name: "todo.txt", isDirectory: false, contents: try rig.local("mine"))
        #expect(result.conflictCopy != nil)
        #expect(try rig.serverRead("todo.txt") == "server's")
        #expect(try rig.serverRead(result.record.name) == "mine")
    }

    @Test("Deleting a file that changed on the server is refused")
    func deleteRejectedWhenChangedRemotely() async throws {
        let rig = try Rig()
        try rig.serverWrite("keep.txt", "v1")
        try await rig.engine.refresh(folderID: ItemRecord.rootID)
        let rec = try rig.record("/keep.txt")
        try rig.serverWrite("keep.txt", "v2 from a colleague")
        await #expect(throws: EngineError.self) {
            try await rig.engine.delete(id: rec.id, baseContentVersion: rec.contentVersion, recursive: false)
        }
        #expect(try rig.serverRead("keep.txt") == "v2 from a colleague")
        let fresh = try rig.record("/keep.txt")
        try await rig.engine.delete(id: fresh.id, baseContentVersion: fresh.contentVersion, recursive: false)
        #expect(!FileManager.default.fileExists(atPath: rig.server.appendingPathComponent("keep.txt").path))
    }

    @Test("Journey 5: offline, a folder seen before still lists; a dropped connection deletes nothing")
    func offlineServesCacheAndDeletesNothing() async throws {
        let rig = try Rig()
        try rig.serverWrite("Trip/photo1.jpg", "jpg")
        try rig.serverWrite("Trip/photo2.jpg", "jpg")
        try await rig.engine.refresh(folderID: ItemRecord.rootID)
        let trip = try rig.record("/Trip")
        try await rig.engine.refresh(folderID: trip.id)
        #expect(try rig.engine.children(of: trip.id, after: nil, limit: 100).count == 2)

        rig.store.failure = .unreachable("test")
        let outcome = try await rig.engine.refresh(folderID: trip.id, force: true)
        #expect(outcome == .servedFromCache(.unreachable("test")))
        #expect(try rig.engine.children(of: trip.id, after: nil, limit: 100).count == 2)
        #expect(await rig.engine.status.current.state == .blocked)

        // A folder never listed can't be shown offline: that's an error, not an empty folder.
        try rig.serverWrite("Other/x", "x")
        rig.store.failure = nil
        try await rig.engine.refresh(folderID: ItemRecord.rootID, force: true)
        let other = try rig.record("/Other")
        rig.store.failure = .unreachable("test")
        await #expect(throws: EngineError.self) { try await rig.engine.refresh(folderID: other.id) }

        rig.store.failure = nil
        try await rig.engine.refresh(folderID: trip.id, force: true)
        #expect(await rig.engine.status.current.state == .clear)
    }

    @Test("Renames and moves keep the item's identity")
    func renameKeepsIdentity() async throws {
        let rig = try Rig()
        try rig.serverWrite("a.txt", "a")
        try rig.serverWrite("Folder/.keep", "")
        try await rig.engine.refresh(folderID: ItemRecord.rootID)
        let a = try rig.record("/a.txt")
        let folderRec = try rig.record("/Folder")
        let renamed = try await rig.engine.modify(id: a.id, newName: "b.txt", newParentID: folderRec.id, contents: nil, baseContentVersion: a.contentVersion)
        #expect(renamed.record.id == a.id)
        #expect(renamed.record.path.string == "/Folder/b.txt")
        #expect(try rig.serverRead("Folder/b.txt") == "a")

        try rig.serverWrite("c.txt", "c")
        try await rig.engine.refresh(folderID: ItemRecord.rootID, force: true)
        let c = try rig.record("/c.txt")
        await #expect(throws: EngineError.self) {
            _ = try await rig.engine.modify(id: c.id, newName: "Folder", newParentID: nil, contents: nil, baseContentVersion: nil)
        }
    }

    @Test("Finder metadata never uploads")
    func excludesMetadata() async throws {
        let rig = try Rig()
        await #expect(throws: EngineError.excluded) {
            _ = try await rig.engine.create(parentID: ItemRecord.rootID, name: ".DS_Store", isDirectory: false, contents: try rig.local("x"))
        }
    }

    @Test("Keep Downloaded protects files from eviction")
    func pinnedFilesStay() async throws {
        let rig = try Rig()
        try rig.serverWrite("Pinned/big.bin", String(repeating: "p", count: 1000))
        try rig.serverWrite("loose.bin", String(repeating: "l", count: 1000))
        try await rig.engine.refresh(folderID: ItemRecord.rootID)
        let pinnedFolder = try rig.record("/Pinned")
        try await rig.engine.refresh(folderID: pinnedFolder.id)
        let big = try rig.record("/Pinned/big.bin")
        let loose = try rig.record("/loose.bin")
        try rig.engine.database.replaceMaterialized(with: [big.id, loose.id])
        try rig.engine.setPinned(ids: [pinnedFolder.id], pinned: true)
        #expect(rig.engine.isPinned(id: big.id))
        #expect(rig.engine.evictionPlan(limit: 500).map(\.id) == [loose.id])
        try rig.engine.setPinned(ids: [pinnedFolder.id], pinned: false)
        #expect(Set(rig.engine.evictionPlan(limit: 0).map(\.id)) == [big.id, loose.id])
    }
}

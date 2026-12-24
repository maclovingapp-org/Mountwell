import Foundation
import Testing
@testable import MountwellCore

/// A server that can be told to fail one kind of call.
private final class FlakyStore: RemoteStore, @unchecked Sendable {
    let inner: LocalFolderStore
    var statFailure: RemoteError?
    init(_ inner: LocalFolderStore) { self.inner = inner }
    var capabilities: RemoteCapabilities { inner.capabilities }
    func validate() async throws {}
    func list(_ directory: RemotePath) async throws -> [RemoteEntry] { try await inner.list(directory) }
    func stat(_ path: RemotePath) async throws -> RemoteEntry {
        if let statFailure { throw statFailure }
        return try await inner.stat(path)
    }
    func download(_ path: RemotePath, to destination: URL, range: Range<Int64>?, progress: TransferProgress?) async throws {
        try await inner.download(path, to: destination, range: range, progress: progress)
    }
    func upload(from source: URL, to path: RemotePath, progress: TransferProgress?) async throws -> RemoteEntry {
        try await inner.upload(from: source, to: path, progress: progress)
    }
    func createDirectory(_ path: RemotePath) async throws -> RemoteEntry { try await inner.createDirectory(path) }
    func move(_ from: RemotePath, to: RemotePath, isDirectory: Bool) async throws -> RemoteEntry {
        try await inner.move(from, to: to, isDirectory: isDirectory)
    }
    func delete(_ path: RemotePath, isDirectory: Bool) async throws { try await inner.delete(path, isDirectory: isDirectory) }
}

@Suite("Nothing is lost or left behind")
struct CoreSafetyTests {
    @Test("When the server can't be checked, a save fails instead of replacing what's there")
    func failedCheckNeverOverwrites() async throws {
        let base = tempDirectory()
        let store = FlakyStore(LocalFolderStore(root: base.appendingPathComponent("server")))
        let engine = ConnectionEngine(connectionID: UUID(), store: store, database: try ItemDatabase(url: base.appendingPathComponent("i.sqlite")),
                                      status: StatusReporter(id: UUID(), board: nil), deviceName: "Mac", minimumRefreshInterval: 0)
        let onServer = base.appendingPathComponent("server/plan.md")
        try Data("theirs".utf8).write(to: onServer)
        let mine = base.appendingPathComponent("mine")
        try Data("mine".utf8).write(to: mine)

        store.statFailure = .timedOut
        await #expect(throws: EngineError.remote(.timedOut)) {
            _ = try await engine.create(parentID: ItemRecord.rootID, name: "plan.md", isDirectory: false, contents: mine)
        }
        store.statFailure = nil
        try await engine.refresh(folderID: ItemRecord.rootID)
        let record = try #require(try engine.database.record(path: RemotePath("/plan.md")!))
        try Data("theirs, edited".utf8).write(to: onServer)
        store.statFailure = .timedOut
        await #expect(throws: EngineError.remote(.timedOut)) {
            _ = try await engine.modify(id: record.id, newName: nil, newParentID: nil, contents: mine, baseContentVersion: record.contentVersion)
        }
        #expect(try String(contentsOf: onServer, encoding: .utf8) == "theirs, edited")
    }

    @Test("Renaming and deleting a folder with a decomposed accent covers everything inside")
    func decomposedFolderNames() throws {
        let db = try ItemDatabase(url: tempDirectory().appendingPathComponent("i.sqlite"))
        let folder = RemotePath("/Cafe\u{301} e\u{301}te\u{301}")!
        let top = try db.upsert(RemoteEntry(path: folder, isDirectory: true))
        _ = try db.upsert(RemoteEntry(path: folder.appending("Sub"), isDirectory: true))
        let deep = try db.upsert(RemoteEntry(path: folder.appending("Sub").appending("a.txt"), isDirectory: false, size: 1))
        let sibling = try db.upsert(RemoteEntry(path: RemotePath("/Cafe\u{301} e\u{301}te\u{301}0")!, isDirectory: false, size: 1))
        try db.move(id: top.id, to: RemotePath("/Renamed")!)
        #expect(try db.record(id: deep.id)?.path.string == "/Renamed/Sub/a.txt")
        try db.move(id: top.id, to: folder)
        try db.remove(id: top.id)
        #expect(try db.record(id: deep.id) == nil)
        #expect(try db.record(id: sibling.id) != nil)
    }

    @Test("A server that lists the same name twice doesn't break the folder")
    func duplicateNames() throws {
        let db = try ItemDatabase(url: tempDirectory().appendingPathComponent("i.sqlite"))
        let entry = RemoteEntry(path: RemotePath("/a.txt")!, isDirectory: false, size: 1)
        try db.applyListing(directoryID: ItemRecord.rootID, entries: [entry, entry], listingStartedAt: Date())
        #expect(try db.childCount(of: ItemRecord.rootID) == 1)
    }

    @Test("A slash can't hide behind a combining accent")
    func hiddenSlash() {
        #expect(!RemotePath.isValidName("../\u{301}x"))
        #expect(RemotePath("/..\u{2f}\u{301}x") == nil)
        #expect(RemotePath("/a/\u{301}b")?.components.count == 2)
    }

    @Test func oddSizesAndDatesAreHarmless() {
        let entry = RemoteEntry(path: RemotePath("/a")!, isDirectory: false, size: -5, modified: Date(timeIntervalSince1970: .infinity))
        #expect(entry.size == 0 && entry.contentToken == "s:0-0")
    }

    @Test func partialRangesStayInsideTheFile() {
        #expect(PartialRange.aligned(location: 100, length: 10, alignment: 4096, fileSize: 20_000) == 0..<20_000)
        #expect(PartialRange.aligned(location: 9000, length: 10, alignment: 4096, fileSize: 100_000, readAhead: 0) == 8192..<12_288)
        #expect(PartialRange.aligned(location: 99_999, length: .max, alignment: 4096, fileSize: 100_000) == 98_304..<100_000)
        #expect(PartialRange.aligned(location: 5000, length: 10, alignment: 4096, fileSize: 100) == nil)
        #expect(PartialRange.aligned(location: 0, length: 0, alignment: 0, fileSize: 0) == nil)
        #expect(PartialRange.aligned(location: 0, length: 1, alignment: .max, fileSize: 100) == 0..<100)
    }

    @Test("New sign-in details take over from the old backend")
    func reloadableStore() async throws {
        let old = LocalFolderStore(root: tempDirectory()), next = LocalFolderStore(root: tempDirectory())
        old.failure = .unauthorized
        let store = ReloadableStore(old)
        await #expect(throws: RemoteError.unauthorized) { _ = try await store.list(.root) }
        await store.replace(with: next)
        #expect(try await store.list(.root).isEmpty)
    }

    @Test("Renaming a small folder is quick among 100,000 known items")
    func renameInLargeDatabase() throws {
        let db = try ItemDatabase(url: tempDirectory().appendingPathComponent("i.sqlite"))
        for f in 0..<10 {
            let folder = RemotePath("/folder-\(f)")!
            let record = try db.upsert(RemoteEntry(path: folder, isDirectory: true))
            try db.applyListing(directoryID: record.id, entries: (0..<10_000).map {
                RemoteEntry(path: folder.appending("file-\($0)"), isDirectory: false, size: 1)
            }, listingStartedAt: Date())
        }
        let small = try db.upsert(RemoteEntry(path: RemotePath("/small")!, isDirectory: true))
        _ = try db.upsert(RemoteEntry(path: RemotePath("/small/x")!, isDirectory: false, size: 1))
        let elapsed = try ContinuousClock().measure {
            for i in 0..<50 { try db.move(id: small.id, to: RemotePath("/small-\(i)")!) }
        }
        print("50 folder renames among 100,000 items: \(elapsed)")
        #expect(elapsed < .seconds(1))
    }
}

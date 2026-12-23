import Foundation
import Testing
@testable import MountwellCore

func tempDirectory() -> URL {
    let url = FileManager.default.temporaryDirectory.appendingPathComponent("mw-tests-\(UUID().uuidString)", isDirectory: true)
    try? FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
    return url
}

func file(_ path: String, size: Int64 = 10, etag: String? = nil, modified: Date? = Date(timeIntervalSince1970: 1_800_000_000), serverID: String? = nil) -> RemoteEntry {
    RemoteEntry(path: RemotePath(path)!, isDirectory: false, size: size, modified: modified, etag: etag, serverID: serverID)
}

func folder(_ path: String, serverID: String? = nil) -> RemoteEntry {
    RemoteEntry(path: RemotePath(path)!, isDirectory: true, serverID: serverID)
}

@Suite("RemotePath")
struct RemotePathTests {
    @Test func parsesAndNormalises() {
        #expect(RemotePath("/a/b/")?.string == "/a/b")
        #expect(RemotePath("a//b")?.components == ["a", "b"])
        #expect(RemotePath("/")?.isRoot == true)
        #expect(RemotePath("")?.isRoot == true)
    }

    @Test func rejectsEscapes() {
        #expect(RemotePath("/a/../b") == nil)
        #expect(RemotePath("/./a") == nil)
    }

    @Test func rebasesDescendants() {
        let p = RemotePath("/Projects/2026/brief.pdf")!
        #expect(p.isDescendant(of: RemotePath("/Projects")!))
        #expect(!p.isDescendant(of: RemotePath("/Proj")!))
        #expect(p.rebased(from: RemotePath("/Projects")!, to: RemotePath("/Archive/Old")!).string == "/Archive/Old/2026/brief.pdf")
    }
}

@Suite("Listing diff")
struct ListingDiffTests {
    let now = Date(timeIntervalSince1970: 1_900_000_000)

    func record(_ id: String, _ entry: RemoteEntry, synced: Date? = nil) -> ItemRecord {
        ItemRecord(id: id, parentID: "root", path: entry.path, isDirectory: entry.isDirectory, size: entry.size, modified: entry.modified,
                   etag: entry.etag, serverID: entry.serverID, contentToken: entry.contentToken, syncedAt: synced)
    }

    @Test func addsUpdatesAndRemoves() {
        let existing = [record("1", file("/a.txt", etag: "x")), record("2", file("/b.txt", etag: "y"))]
        let diff = ListingDiff.compute(existing: existing, entries: [file("/a.txt", etag: "x2"), file("/c.txt")], listingStartedAt: now)
        #expect(diff.updated.map(\.id) == ["1"])
        #expect(diff.added.map(\.name) == ["c.txt"])
        #expect(diff.removed == ["2"])
    }

    @Test func unchangedItemsProduceNothing() {
        let a = file("/a.txt", etag: "x")
        let diff = ListingDiff.compute(existing: [record("1", a)], entries: [a], listingStartedAt: now)
        #expect(diff.isEmpty)
    }

    @Test func detectsRenameByEtag() {
        let old = file("/draft.txt", size: 99, etag: "abc")
        let diff = ListingDiff.compute(existing: [record("7", old)], entries: [file("/final.txt", size: 99, etag: "abc")], listingStartedAt: now)
        #expect(diff.renamed.map(\.id) == ["7"])
        #expect(diff.added.isEmpty && diff.removed.isEmpty)
    }

    @Test func detectsFolderRenameByServerID() {
        let diff = ListingDiff.compute(existing: [record("9", folder("/Old", serverID: "42"))], entries: [folder("/New", serverID: "42")], listingStartedAt: now)
        #expect(diff.renamed.first?.id == "9")
    }

    @Test func withoutIdentityARenameIsRemoveAndAdd() {
        let diff = ListingDiff.compute(existing: [record("9", folder("/Old"))], entries: [folder("/New")], listingStartedAt: now)
        #expect(diff.removed == ["9"])
        #expect(diff.added.map(\.name) == ["New"])
    }

    @Test func staleListingNeverRemovesWhatMountwellJustWrote() {
        let fresh = record("5", file("/just-uploaded.txt"), synced: now.addingTimeInterval(5))
        let diff = ListingDiff.compute(existing: [fresh], entries: [], listingStartedAt: now)
        #expect(diff.removed.isEmpty)
    }

    @Test func typeChangeReplacesTheItem() {
        let diff = ListingDiff.compute(existing: [record("1", file("/x"))], entries: [folder("/x")], listingStartedAt: now)
        #expect(diff.removed == ["1"])
        #expect(diff.added.first?.isDirectory == true)
    }
}

@Suite("Item database")
struct ItemDatabaseTests {
    func makeDB() throws -> (ItemDatabase, URL) {
        let url = tempDirectory().appendingPathComponent("Items.sqlite")
        return (try ItemDatabase(url: url), url)
    }

    @Test func listingAssignsStableIDs() throws {
        let (db, _) = try makeDB()
        let started = Date()
        try db.applyListing(directoryID: ItemRecord.rootID, entries: [folder("/Docs"), file("/a.txt", etag: "1")], listingStartedAt: started)
        let id = try #require(try db.record(path: RemotePath("/a.txt")!)).id
        try db.applyListing(directoryID: ItemRecord.rootID, entries: [folder("/Docs"), file("/a.txt", etag: "2")], listingStartedAt: Date())
        let after = try #require(try db.record(path: RemotePath("/a.txt")!))
        #expect(after.id == id)
        #expect(after.contentToken == "e:2")
    }

    @Test func folderRenameKeepsIDsAndMovesChildren() throws {
        let (db, _) = try makeDB()
        try db.applyListing(directoryID: ItemRecord.rootID, entries: [folder("/Docs", serverID: "d1")], listingStartedAt: Date())
        let docs = try #require(try db.record(path: RemotePath("/Docs")!))
        try db.applyListing(directoryID: docs.id, entries: [file("/Docs/x.txt", etag: "x"), folder("/Docs/Sub")], listingStartedAt: Date())
        let sub = try #require(try db.record(path: RemotePath("/Docs/Sub")!))
        try db.applyListing(directoryID: sub.id, entries: [file("/Docs/Sub/deep.txt", etag: "d")], listingStartedAt: Date())
        let deepID = try #require(try db.record(path: RemotePath("/Docs/Sub/deep.txt")!)).id

        try db.applyListing(directoryID: ItemRecord.rootID, entries: [folder("/Papers", serverID: "d1")], listingStartedAt: Date())
        let papers = try #require(try db.record(path: RemotePath("/Papers")!))
        #expect(papers.id == docs.id)
        #expect(try db.record(id: deepID)?.path.string == "/Papers/Sub/deep.txt")
        #expect(try db.record(path: RemotePath("/Docs")!) == nil)
    }

    @Test func removingAFolderRemovesItsTreeAndLogsDeletions() throws {
        let (db, _) = try makeDB()
        try db.applyListing(directoryID: ItemRecord.rootID, entries: [folder("/Docs")], listingStartedAt: Date())
        let docs = try #require(try db.record(path: RemotePath("/Docs")!))
        try db.applyListing(directoryID: docs.id, entries: [file("/Docs/a"), file("/Docs/b")], listingStartedAt: Date())
        let anchor = try db.currentSequence()
        try db.applyListing(directoryID: ItemRecord.rootID, entries: [], listingStartedAt: Date())
        let page = try db.changes(after: anchor)
        #expect(Set(page.deletedIDs).count == 3)
        #expect(page.updated.allSatisfy { $0.isRoot == false })
        #expect(try db.childCount(of: ItemRecord.rootID) == 0)
    }

    @Test func changesPageInOrder() throws {
        let (db, _) = try makeDB()
        let start = try db.currentSequence()
        let entries = (0..<25).map { file("/f\($0).txt") }
        try db.applyListing(directoryID: ItemRecord.rootID, entries: entries, listingStartedAt: Date())
        var anchor = start
        var seen = 0
        var pages = 0
        while true {
            let page = try db.changes(after: anchor, limit: 10)
            seen += page.updated.count
            anchor = page.lastSequence
            pages += 1
            if !page.hasMore { break }
        }
        #expect(seen == 25)
        #expect(pages == 3)
    }

    @Test func pinningIsInherited() throws {
        let (db, _) = try makeDB()
        try db.applyListing(directoryID: ItemRecord.rootID, entries: [folder("/Keep")], listingStartedAt: Date())
        let keep = try #require(try db.record(path: RemotePath("/Keep")!))
        try db.applyListing(directoryID: keep.id, entries: [file("/Keep/a.bin", size: 100)], listingStartedAt: Date())
        let a = try #require(try db.record(path: RemotePath("/Keep/a.bin")!))
        #expect(try !db.isEffectivelyPinned(id: a.id))
        try db.setPinned(id: keep.id, pinned: true)
        #expect(try db.isEffectivelyPinned(id: a.id))
        try db.setMaterialized(id: a.id, true)
        #expect(try db.materializedFiles().first?.pinned == true)
        #expect(try db.materializedBytes() == 100)
    }

    @Test func upsertAfterOwnWriteProtectsFromStaleListing() throws {
        let (db, _) = try makeDB()
        let listingStart = Date()
        try db.upsert(file("/new.txt", etag: "n"), now: listingStart.addingTimeInterval(1))
        try db.applyListing(directoryID: ItemRecord.rootID, entries: [], listingStartedAt: listingStart)
        #expect(try db.record(path: RemotePath("/new.txt")!) != nil)
    }

    @Test func upsertRenameKeepsID() throws {
        let (db, _) = try makeDB()
        let rec = try db.upsert(file("/a.txt", etag: "1"))
        let moved = try db.upsert(file("/b.txt", etag: "1"), id: rec.id)
        #expect(moved.id == rec.id)
        #expect(moved.metadataVersion != rec.metadataVersion)
        #expect(try db.record(path: RemotePath("/a.txt")!) == nil)
    }

    @Test func refusesNewerSchema() throws {
        let (db, url) = try makeDB()
        _ = db
        let raw = try SQLiteConnection(url: url)
        try raw.execute("PRAGMA user_version = 99")
        #expect(throws: SQLiteError.self) { try ItemDatabase(url: url) }
    }

    @Test func uploadSessionsRoundTrip() throws {
        let (db, _) = try makeDB()
        let path = RemotePath("/big.bin")!
        let session = ItemDatabase.UploadSession(uploadID: "u1", localKey: "k", parts: [.init(number: 1, etag: "\"e\"")])
        try db.saveUploadSession(session, for: path)
        #expect(try db.uploadSession(for: path) == session)
        try db.removeUploadSession(for: path)
        #expect(try db.uploadSession(for: path) == nil)
    }

    @Test func tenThousandItemsListAndPageQuickly() throws {
        let (db, _) = try makeDB()
        let entries = (0..<10_000).map { file(String(format: "/item-%05d.dat", $0), etag: "e\($0)") }
        let clock = ContinuousClock()
        let applyTime = try clock.measure {
            try db.applyListing(directoryID: ItemRecord.rootID, entries: entries, listingStartedAt: Date())
        }
        var after: String?
        var count = 0
        let pageTime = try clock.measure {
            while true {
                let page = try db.children(of: ItemRecord.rootID, after: after, limit: 500)
                if page.isEmpty { break }
                count += page.count
                after = page.last?.name
            }
        }
        // Re-applying the same listing (a refresh with nothing new) must be cheap too.
        let refreshTime = try clock.measure {
            try db.applyListing(directoryID: ItemRecord.rootID, entries: entries, listingStartedAt: Date())
        }
        #expect(count == 10_000)
        #expect(applyTime < .seconds(5))
        #expect(pageTime < .seconds(2))
        #expect(refreshTime < .seconds(2))
    }
}

@Suite("Conflict names")
struct ConflictNamerTests {
    let date = Date(timeIntervalSince1970: 1_794_607_800) // 2026-11-13 22:10 UTC
    let utc = TimeZone(identifier: "UTC")!

    @Test func namesTheCopyClearly() {
        let name = ConflictNamer.conflictName(for: "Report.docx", device: "Studio Mac", date: date, timeZone: utc, taken: [])
        #expect(name == "Report (conflict from Studio Mac, 2026-11-13 22.10).docx")
    }

    @Test func neverReusesATakenName() {
        let first = ConflictNamer.conflictName(for: "a.txt", device: "Mac", date: date, timeZone: utc, taken: [])
        let second = ConflictNamer.conflictName(for: "a.txt", device: "Mac", date: date, timeZone: utc, taken: [first])
        #expect(second != first)
        #expect(second.hasSuffix(" 2).txt"))
    }

    @Test func handlesDotFilesAndNoExtension() {
        #expect(ConflictNamer.conflictName(for: ".env", device: "", date: date, timeZone: utc, taken: []) == ".env (conflict, 2026-11-13 22.10)")
        #expect(ConflictNamer.conflictName(for: "Makefile", device: "M", date: date, timeZone: utc, taken: []).hasPrefix("Makefile (conflict from M"))
    }

    @Test func staysWithin255Bytes() {
        let long = String(repeating: "x", count: 250) + ".txt"
        #expect(ConflictNamer.conflictName(for: long, device: "Mac", date: date, timeZone: utc, taken: []).utf8.count <= 255)
    }
}

@Suite("Cache eviction")
struct CachePlannerTests {
    func entry(_ id: String, _ size: Int64, _ age: TimeInterval?, pinned: Bool = false) -> CacheEntry {
        CacheEntry(id: id, size: size, lastUsed: age.map { Date(timeIntervalSince1970: 1_800_000_000 - $0) }, pinned: pinned)
    }

    @Test func underTheLimitEvictsNothing() {
        #expect(CachePlanner.evictionPlan(entries: [entry("a", 10, 1)], limit: 100).isEmpty)
    }

    @Test func evictsLeastRecentlyUsedFirst() {
        let plan = CachePlanner.evictionPlan(entries: [entry("new", 40, 10), entry("old", 40, 1000), entry("mid", 40, 100)], limit: 50)
        #expect(plan.map(\.id) == ["old", "mid"])
    }

    @Test func neverEvictsPinnedOrInUse() {
        let plan = CachePlanner.evictionPlan(entries: [entry("pinned", 500, 9999, pinned: true), entry("open", 50, 5000), entry("x", 50, 1)],
                                             limit: 100, protected: ["open"])
        #expect(plan.map(\.id) == ["x"])
    }
}

@Suite("Refresh scheduler")
struct RefreshSchedulerTests {
    actor Counter {
        var count = 0
        var concurrent = 0
        var maxConcurrent = 0
        func begin() { count += 1; concurrent += 1; maxConcurrent = max(maxConcurrent, concurrent) }
        func end() { concurrent -= 1 }
    }

    @Test func coalescesConcurrentRequestsForTheSameFolder() async throws {
        let counter = Counter()
        let scheduler = RefreshScheduler(maxConcurrent: 2, minimumInterval: 60) { _ in
            await counter.begin()
            try await Task.sleep(for: .milliseconds(100))
            await counter.end()
        }
        try await withThrowingTaskGroup(of: Void.self) { group in
            for _ in 0..<20 { group.addTask { try await scheduler.refresh("root") } }
            try await group.waitForAll()
        }
        #expect(await counter.count == 1)
        // Within the minimum interval, no new listing.
        try await scheduler.refresh("root")
        #expect(await counter.count == 1)
        try await scheduler.refresh("root", force: true)
        #expect(await counter.count == 2)
    }

    @Test func boundsConcurrency() async throws {
        let counter = Counter()
        let scheduler = RefreshScheduler(maxConcurrent: 2, minimumInterval: 0) { _ in
            await counter.begin()
            try await Task.sleep(for: .milliseconds(50))
            await counter.end()
        }
        try await withThrowingTaskGroup(of: Void.self) { group in
            for i in 0..<8 { group.addTask { try await scheduler.refresh("folder-\(i)") } }
            try await group.waitForAll()
        }
        #expect(await counter.count == 8)
        #expect(await counter.maxConcurrent <= 2)
    }
}

@Suite("Stored files")
struct StoredFileTests {
    @Test func readsTheV1ConnectionsFixture() throws {
        let fixture = try #require(Bundle.module.url(forResource: "connections-v1", withExtension: "json", subdirectory: "Fixtures"))
        let dir = tempDirectory()
        try FileManager.default.copyItem(at: fixture, to: dir.appendingPathComponent("Connections.json"))
        let store = ConnectionsStore(container: SharedContainer(root: dir))
        let loaded = try store.load()
        #expect(loaded.count == 1)
        #expect(loaded[0].name == "Studio Archive")
        #expect(loaded[0].locationSummary == "studio-archive on s3.eu-central-1.amazonaws.com")
    }

    @Test func refusesANewerFormatAndLeavesItAlone() throws {
        let dir = tempDirectory()
        let url = dir.appendingPathComponent("Connections.json")
        let original = Data(#"{"formatVersion": 7, "payload": []}"#.utf8)
        try original.write(to: url)
        let store = ConnectionsStore(container: SharedContainer(root: dir))
        #expect(throws: VersionedFileError.newerFormat(7)) { try store.load() }
        #expect(throws: VersionedFileError.newerFormat(7)) { try store.save([]) }
        #expect(try Data(contentsOf: url) == original)
    }

    @Test func setsADamagedFileAsideAndReportsIt() throws {
        let dir = tempDirectory()
        try Data("{not json".utf8).write(to: dir.appendingPathComponent("Connections.json"))
        let store = ConnectionsStore(container: SharedContainer(root: dir))
        do {
            _ = try store.load()
            Issue.record("Expected an error")
        } catch let VersionedFileError.damaged(name) {
            #expect(FileManager.default.fileExists(atPath: dir.appendingPathComponent(name).path))
        }
        #expect(try store.load().isEmpty)
    }

    @Test func roundTripsConnectionsAndSecrets() throws {
        let dir = tempDirectory()
        let store = ConnectionsStore(container: SharedContainer(root: dir))
        let config = ConnectionConfig(name: "Home NAS", kind: .webdav, address: "https://nas.local/dav", username: "me")
        try store.save([config])
        #expect(try store.connection(id: config.id) == config)
        let secrets = InMemorySecretStore()
        try secrets.setSecret(ConnectionSecret(password: "pw"), for: config.id)
        #expect(try secrets.secret(for: config.id)?.password == "pw")
    }

    @Test func statusRoundTrip() throws {
        let board = StatusBoard(container: SharedContainer(root: tempDirectory()))
        let id = UUID()
        var status = ConnectionStatus(state: .working, activities: [.init(id: "1", kind: .upload, name: "a.mov", bytesDone: 5, bytesTotal: 10)])
        status.problem = ConnectionStatus.problem(for: .unauthorized)
        board.write(status, for: id)
        let read = try #require(board.read(id))
        #expect(read.activities.first?.fraction == 0.5)
        #expect(read.problem?.needsSettings == true)
    }
}

@Suite("Connection form")
struct ConnectionConfigTests {
    @Test func validatesEachKind() {
        let s3 = ConnectionConfig(name: "x", kind: .s3, address: "http://example.com", username: "AK", bucket: "b")
        #expect(s3.validationProblems(hasSecret: true).contains("Use https:// for servers other than this Mac."))
        let local = ConnectionConfig(name: "x", kind: .s3, address: "http://127.0.0.1:9000", username: "AK", bucket: "b")
        #expect(local.validationProblems(hasSecret: true).isEmpty)
        let sftp = ConnectionConfig(name: "x", kind: .sftp, address: "host", port: 70000, username: "me")
        #expect(sftp.validationProblems(hasSecret: false).count == 2)
        let dav = ConnectionConfig(name: "a/b", kind: .webdav, address: "https://dav.example.com/files")
        #expect(dav.validationProblems(hasSecret: false) == ["The name can't contain / or :."])
        #expect(dav.locationSummary == "dav.example.com/files")
    }

    @Test func formatsBytes() {
        #expect(ByteFormat.parts(1_500_000_000).unit == "GB")
    }
}

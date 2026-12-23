import FileProvider
import MountwellCore

/// Sync anchors are `<database epoch>:<change sequence>`. An anchor from another epoch (the database was
/// recreated) is expired, and the system re-enumerates.
enum Anchor {
    static func make(epoch: String, sequence: Int64) -> NSFileProviderSyncAnchor {
        NSFileProviderSyncAnchor(Data("\(epoch):\(sequence)".utf8))
    }

    static func parse(_ anchor: NSFileProviderSyncAnchor, epoch: String) -> Int64? {
        let text = String(decoding: anchor.rawValue, as: UTF8.self)
        let parts = text.split(separator: ":")
        guard parts.count == 2, String(parts[0]) == epoch else { return nil }
        return Int64(parts[1])
    }
}

/// Lists one folder. The first page refreshes it from the server (coalesced, rate-limited); when the
/// server can't be reached, a folder seen before is served from what was last seen.
final class FolderEnumerator: NSObject, NSFileProviderEnumerator {
    let folderID: String
    let context: ExtensionContext
    private var task: Task<Void, Never>?

    init(folderID: String, context: ExtensionContext) {
        self.folderID = folderID
        self.context = context
    }

    func invalidate() {
        task?.cancel()
    }

    func enumerateItems(for observer: NSFileProviderEnumerationObserver, startingAt page: NSFileProviderPage) {
        let after: String? = {
            let raw = page.rawValue
            if raw == NSFileProviderPage.initialPageSortedByName as Data || raw == NSFileProviderPage.initialPageSortedByDate as Data {
                return nil
            }
            return String(data: raw, encoding: .utf8)
        }()
        let pageSize = min(max(observer.suggestedPageSize ?? 500, 100), 1000)
        let observerBox = UncheckedSendable(observer)
        task = Task { [folderID, context] in
            let observer = observerBox.value
            let engine = context.engine
            if after == nil {
                do {
                    _ = try await engine.refresh(folderID: folderID)
                } catch EngineError.noSuchItem {
                    observer.finishEnumeratingWithError(NSFileProviderError(.noSuchItem))
                    return
                } catch {
                    observer.finishEnumeratingWithError(ErrorMapping.system(error))
                    return
                }
            }
            do {
                let children = try engine.children(of: folderID, after: after, limit: pageSize)
                observer.didEnumerate(children.map { context.item(for: $0) })
                if children.count == pageSize, let last = children.last {
                    observer.finishEnumerating(upTo: NSFileProviderPage(Data(last.name.utf8)))
                } else {
                    observer.finishEnumerating(upTo: nil)
                }
            } catch {
                observer.finishEnumeratingWithError(ErrorMapping.system(error))
            }
        }
    }

    func enumerateChanges(for observer: NSFileProviderChangeObserver, from syncAnchor: NSFileProviderSyncAnchor) {
        // Replicated extensions report changes through the working set; folders have none of their own.
        do {
            let epoch = context.engine.database.epoch
            guard Anchor.parse(syncAnchor, epoch: epoch) != nil else {
                observer.finishEnumeratingWithError(NSFileProviderError(.syncAnchorExpired))
                return
            }
            observer.finishEnumeratingChanges(upTo: Anchor.make(epoch: epoch, sequence: try context.engine.database.currentSequence()), moreComing: false)
        } catch {
            observer.finishEnumeratingWithError(ErrorMapping.system(error))
        }
    }

    func currentSyncAnchor(completionHandler: @escaping (NSFileProviderSyncAnchor?) -> Void) {
        let db = context.engine.database
        completionHandler(Anchor.make(epoch: db.epoch, sequence: (try? db.currentSequence()) ?? 0))
    }
}

/// The working set: every item Mountwell knows, and the change log since a sync anchor.
final class WorkingSetEnumerator: NSObject, NSFileProviderEnumerator {
    let context: ExtensionContext

    init(context: ExtensionContext) {
        self.context = context
    }

    func invalidate() {}

    func enumerateItems(for observer: NSFileProviderEnumerationObserver, startingAt page: NSFileProviderPage) {
        // The system learns about items as folders are listed and through changes; nothing to list up front.
        observer.finishEnumerating(upTo: nil)
    }

    func enumerateChanges(for observer: NSFileProviderChangeObserver, from syncAnchor: NSFileProviderSyncAnchor) {
        let db = context.engine.database
        guard let sequence = Anchor.parse(syncAnchor, epoch: db.epoch) else {
            observer.finishEnumeratingWithError(NSFileProviderError(.syncAnchorExpired))
            return
        }
        do {
            let page = try db.changes(after: sequence, limit: 500)
            let updated = page.updated.filter { !$0.isRoot }.map { context.item(for: $0) }
            if !updated.isEmpty { observer.didUpdate(updated) }
            if !page.deletedIDs.isEmpty { observer.didDeleteItems(withIdentifiers: page.deletedIDs.map(ItemID.system)) }
            observer.finishEnumeratingChanges(upTo: Anchor.make(epoch: db.epoch, sequence: page.lastSequence), moreComing: page.hasMore)
        } catch {
            observer.finishEnumeratingWithError(ErrorMapping.system(error))
        }
    }

    func currentSyncAnchor(completionHandler: @escaping (NSFileProviderSyncAnchor?) -> Void) {
        let db = context.engine.database
        completionHandler(Anchor.make(epoch: db.epoch, sequence: (try? db.currentSequence()) ?? 0))
    }
}

/// Passes a non-Sendable system object into a task that is its only user.
struct UncheckedSendable<T>: @unchecked Sendable {
    let value: T
    init(_ value: T) { self.value = value }
}

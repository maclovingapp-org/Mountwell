import FileProvider
import Foundation
import MountwellCore

/// Mountwell's File Provider extension: one instance per connection (domain).
final class FileProviderExtension: NSObject, NSFileProviderReplicatedExtension, NSFileProviderCustomAction, NSFileProviderPartialContentFetching {
    private let domain: NSFileProviderDomain
    private let contextResult: Result<ExtensionContext, Error>

    static let keepDownloadedAction = NSFileProviderExtensionActionIdentifier("com.macloving.mountwell.action.keep-downloaded")
    static let allowRemovingAction = NSFileProviderExtensionActionIdentifier("com.macloving.mountwell.action.allow-removing")

    required init(domain: NSFileProviderDomain) {
        self.domain = domain
        contextResult = Result { try ExtensionContext(domain: domain) }
        super.init()
    }

    func invalidate() {
        if case .success(let context) = contextResult { context.invalidate() }
    }

    private func context() throws -> ExtensionContext {
        try contextResult.get()
    }

    /// Runs async work for a callback-style system call and returns a cancellable progress.
    private func run(totalUnits: Int64 = 1, _ body: @escaping @Sendable (Progress) async throws -> Void, onError: @escaping @Sendable (Error) -> Void) -> Progress {
        let progress = Progress(totalUnitCount: max(1, totalUnits))
        let task = Task {
            do {
                try await body(progress)
            } catch {
                onError(ErrorMapping.system(error))
            }
        }
        progress.cancellationHandler = { task.cancel() }
        return progress
    }

    // MARK: - Items

    func item(for identifier: NSFileProviderItemIdentifier, request: NSFileProviderRequest,
              completionHandler: @escaping (NSFileProviderItem?, Error?) -> Void) -> Progress {
        let progress = Progress(totalUnitCount: 1)
        do {
            let context = try context()
            guard let record = try context.engine.database.record(id: ItemID.local(identifier)) else {
                completionHandler(nil, NSError.fileProviderErrorForNonExistentItem(withIdentifier: identifier))
                return progress
            }
            completionHandler(context.item(for: record), nil)
        } catch {
            completionHandler(nil, ErrorMapping.system(error))
        }
        progress.completedUnitCount = 1
        return progress
    }

    func enumerator(for containerItemIdentifier: NSFileProviderItemIdentifier, request: NSFileProviderRequest) throws -> NSFileProviderEnumerator {
        let context = try context()
        if containerItemIdentifier == .workingSet { return WorkingSetEnumerator(context: context) }
        if containerItemIdentifier == .trashContainer { throw NSFileProviderError(.noSuchItem) }
        let id = ItemID.local(containerItemIdentifier)
        guard let record = try context.engine.database.record(id: id), record.isDirectory else {
            throw NSError.fileProviderErrorForNonExistentItem(withIdentifier: containerItemIdentifier)
        }
        return FolderEnumerator(folderID: id, context: context)
    }

    // MARK: - Downloading

    func fetchContents(for itemIdentifier: NSFileProviderItemIdentifier, version requestedVersion: NSFileProviderItemVersion?,
                       request: NSFileProviderRequest, completionHandler: @escaping (URL?, NSFileProviderItem?, Error?) -> Void) -> Progress {
        let handler = UncheckedSendable(completionHandler)
        do {
            let context = try context()
            let id = ItemID.local(itemIdentifier)
            let size = (try? context.engine.database.record(id: id))?.size ?? 1
            return run(totalUnits: size, { progress in
                let url = try Self.temporaryFile(context)
                let record = try await context.engine.fetch(id: id, to: url) { done in progress.completedUnitCount = done }
                try? context.engine.database.setMaterialized(id: id, true)
                handler.value(url, context.item(for: record), nil)
            }, onError: { handler.value(nil, nil, $0) })
        } catch {
            completionHandler(nil, nil, ErrorMapping.system(error))
            return Progress()
        }
    }

    /// Range downloads let apps start reading large files before the whole file has arrived.
    func fetchPartialContents(for itemIdentifier: NSFileProviderItemIdentifier, version requestedVersion: NSFileProviderItemVersion,
                              request: NSFileProviderRequest, minimalRange requestedRange: NSRange, aligningTo alignment: Int,
                              options: NSFileProviderFetchContentsOptions,
                              completionHandler: @escaping (URL?, NSFileProviderItem?, NSRange, NSFileProviderMaterializationFlags, Error?) -> Void) -> Progress {
        let handler = UncheckedSendable(completionHandler)
        do {
            let context = try context()
            let id = ItemID.local(itemIdentifier)
            guard let record = try context.engine.database.record(id: id) else {
                completionHandler(nil, nil, NSRange(location: 0, length: 0), [], NSError.fileProviderErrorForNonExistentItem(withIdentifier: itemIdentifier))
                return Progress()
            }
            let size = Int(record.size)
            // Read ahead generously (8 MB) so sequential readers don't wait on every block. A request outside the
            // file (it shrank, or it's empty) gets the whole file.
            let range = PartialRange.aligned(location: requestedRange.location, length: requestedRange.length,
                                             alignment: alignment, fileSize: size) ?? 0..<size
            let start = range.lowerBound
            let end = range.upperBound
            let whole = start == 0 && end >= size
            if options.contains(.strictVersioning), Data(record.contentVersion.utf8) != requestedVersion.contentVersion {
                completionHandler(nil, nil, NSRange(location: 0, length: 0), [], NSFileProviderError(.versionNoLongerAvailable))
                return Progress()
            }
            return run(totalUnits: Int64(end - start), { progress in
                let url = try Self.temporaryFile(context)
                let updated = try await context.engine.fetch(id: id, to: url, range: whole ? nil : Int64(start)..<Int64(end)) { done in
                    progress.completedUnitCount = done
                }
                let range = whole ? NSRange(location: 0, length: Int(updated.size)) : NSRange(location: start, length: end - start)
                handler.value(url, context.item(for: updated), range, whole ? [] : [], nil)
            }, onError: { handler.value(nil, nil, NSRange(location: 0, length: 0), [], $0) })
        } catch {
            completionHandler(nil, nil, NSRange(location: 0, length: 0), [], ErrorMapping.system(error))
            return Progress()
        }
    }

    private static func temporaryFile(_ context: ExtensionContext) throws -> URL {
        let dir = try context.manager?.temporaryDirectoryURL() ?? FileManager.default.temporaryDirectory
        return dir.appendingPathComponent("mw-\(UUID().uuidString)")
    }

    // MARK: - Changes made on this Mac

    func createItem(basedOn itemTemplate: NSFileProviderItem, fields: NSFileProviderItemFields, contents url: URL?,
                    options: NSFileProviderCreateItemOptions = [], request: NSFileProviderRequest,
                    completionHandler: @escaping (NSFileProviderItem?, NSFileProviderItemFields, Bool, Error?) -> Void) -> Progress {
        let handler = UncheckedSendable(completionHandler)
        do {
            let context = try context()
            let isDirectory = itemTemplate.contentType == .folder || (itemTemplate.contentType?.conforms(to: .folder) ?? false)
            if itemTemplate.contentType == .symbolicLink || itemTemplate.contentType == .aliasFile {
                completionHandler(nil, [], false, NSFileProviderError(.excludedFromSync))
                return Progress()
            }
            let parentID = ItemID.local(itemTemplate.parentItemIdentifier)
            let name = itemTemplate.filename
            let size = itemTemplate.documentSize??.int64Value ?? 1
            let urlBox = UncheckedSendable(url)
            return run(totalUnits: size, { progress in
                let result = try await context.engine.create(parentID: parentID, name: name, isDirectory: isDirectory, contents: urlBox.value,
                                                             mayAlreadyExist: options.contains(.mayAlreadyExist)) { done in
                    progress.completedUnitCount = done
                }
                // A conflict copy keeps this Mac's content under a new name, which the system applies.
                handler.value(context.item(for: result.record), [], false, nil)
            }, onError: { handler.value(nil, [], false, $0) })
        } catch {
            completionHandler(nil, [], false, ErrorMapping.system(error))
            return Progress()
        }
    }

    func modifyItem(_ item: NSFileProviderItem, baseVersion version: NSFileProviderItemVersion, changedFields: NSFileProviderItemFields,
                    contents newContents: URL?, options: NSFileProviderModifyItemOptions = [], request: NSFileProviderRequest,
                    completionHandler: @escaping (NSFileProviderItem?, NSFileProviderItemFields, Bool, Error?) -> Void) -> Progress {
        let handler = UncheckedSendable(completionHandler)
        do {
            let context = try context()
            let id = ItemID.local(item.itemIdentifier)
            let newName = changedFields.contains(.filename) ? item.filename : nil
            let newParent = changedFields.contains(.parentItemIdentifier) ? ItemID.local(item.parentItemIdentifier) : nil
            let contents = changedFields.contains(.contents) ? newContents : nil
            let lastUsed = changedFields.contains(.lastUsedDate) ? (item.lastUsedDate ?? nil) : nil
            let base = String(data: version.contentVersion, encoding: .utf8)
            let size = item.documentSize??.int64Value ?? 1
            let contentsBox = UncheckedSendable(contents)
            return run(totalUnits: size, { progress in
                if newName != nil, let name = newName, ConnectionEngine.isExcluded(name) {
                    throw EngineError.excluded
                }
                let result = try await context.engine.modify(id: id, newName: newName, newParentID: newParent, contents: contentsBox.value,
                                                             baseContentVersion: base, lastUsed: lastUsed) { done in
                    progress.completedUnitCount = done
                }
                // Fields Mountwell doesn't store (tags, Finder flags, extended attributes) stay local.
                let unhandled = changedFields.subtracting([.contents, .filename, .parentItemIdentifier, .lastUsedDate, .contentModificationDate, .creationDate])
                handler.value(context.item(for: result.record), unhandled, result.needsFetch, nil)
            }, onError: { handler.value(nil, [], false, $0) })
        } catch {
            completionHandler(nil, [], false, ErrorMapping.system(error))
            return Progress()
        }
    }

    func deleteItem(identifier: NSFileProviderItemIdentifier, baseVersion version: NSFileProviderItemVersion,
                    options: NSFileProviderDeleteItemOptions = [], request: NSFileProviderRequest,
                    completionHandler: @escaping (Error?) -> Void) -> Progress {
        let handler = UncheckedSendable(completionHandler)
        do {
            let context = try context()
            let id = ItemID.local(identifier)
            let base = String(data: version.contentVersion, encoding: .utf8)
            return run({ _ in
                do {
                    try await context.engine.delete(id: id, baseContentVersion: base, recursive: options.contains(.recursive))
                    handler.value(nil)
                } catch EngineError.deletionRejected(let updated) {
                    handler.value(NSError.fileProviderErrorForRejectedDeletion(of: context.item(for: updated)))
                }
            }, onError: { handler.value($0) })
        } catch {
            completionHandler(ErrorMapping.system(error))
            return Progress()
        }
    }

    func materializedItemsDidChange(completionHandler: @escaping () -> Void) {
        let handler = UncheckedSendable(completionHandler)
        guard let context = try? context() else { completionHandler(); return }
        Task {
            await context.materializedItemsChanged()
            handler.value()
        }
    }

    // MARK: - Keep Downloaded (Finder actions)

    func performAction(identifier actionIdentifier: NSFileProviderExtensionActionIdentifier, onItemsWithIdentifiers itemIdentifiers: [NSFileProviderItemIdentifier],
                       completionHandler: @escaping (Error?) -> Void) -> Progress {
        let progress = Progress(totalUnitCount: 1)
        do {
            let context = try context()
            let ids = itemIdentifiers.map(ItemID.local)
            switch actionIdentifier {
            case Self.keepDownloadedAction:
                try context.engine.setPinned(ids: ids, pinned: true)
                // Files download now; folders download eagerly through their content policy.
                for identifier in itemIdentifiers {
                    context.manager?.requestDownloadForItem(withIdentifier: identifier) { _ in }
                }
            case Self.allowRemovingAction:
                try context.engine.setPinned(ids: ids, pinned: false)
            default:
                break
            }
            context.signalWorkingSet()
            completionHandler(nil)
        } catch {
            completionHandler(ErrorMapping.system(error))
        }
        progress.completedUnitCount = 1
        return progress
    }
}

import FileProvider
import MountwellCore
import UniformTypeIdentifiers

/// Maps Mountwell's item IDs to the system's and back.
enum ItemID {
    static func system(_ id: String) -> NSFileProviderItemIdentifier {
        id == ItemRecord.rootID ? .rootContainer : NSFileProviderItemIdentifier(id)
    }

    static func local(_ identifier: NSFileProviderItemIdentifier) -> String {
        identifier == .rootContainer ? ItemRecord.rootID : identifier.rawValue
    }
}

/// One item as the File Provider system sees it.
final class FileProviderItem: NSObject, NSFileProviderItem {
    let record: ItemRecord
    let pinned: Bool

    init(_ record: ItemRecord, pinned: Bool) {
        self.record = record
        self.pinned = pinned
    }

    var itemIdentifier: NSFileProviderItemIdentifier { ItemID.system(record.id) }
    var parentItemIdentifier: NSFileProviderItemIdentifier {
        record.parentID.map(ItemID.system) ?? .rootContainer
    }
    var filename: String { record.isRoot ? MountwellIdentity.name : record.name }

    var contentType: UTType {
        if record.isDirectory { return .folder }
        let ext = (record.name as NSString).pathExtension
        return UTType(filenameExtension: ext) ?? .data
    }

    var documentSize: NSNumber? { record.isDirectory ? nil : NSNumber(value: record.size) }
    var contentModificationDate: Date? { record.modified }
    var creationDate: Date? { record.modified }
    var lastUsedDate: Date? { record.lastUsed }

    var itemVersion: NSFileProviderItemVersion {
        NSFileProviderItemVersion(contentVersion: Data(record.contentVersion.utf8), metadataVersion: Data(record.metadataVersion.utf8))
    }

    var capabilities: NSFileProviderItemCapabilities {
        if record.isRoot {
            return [.allowsReading, .allowsContentEnumerating, .allowsAddingSubItems]
        }
        if record.isDirectory {
            return [.allowsReading, .allowsContentEnumerating, .allowsAddingSubItems, .allowsRenaming, .allowsReparenting, .allowsDeleting]
        }
        return [.allowsReading, .allowsWriting, .allowsRenaming, .allowsReparenting, .allowsDeleting]
    }

    /// "Keep Downloaded" folders and files download eagerly and are never evicted.
    var contentPolicy: NSFileProviderContentPolicy {
        if record.pinned { return .downloadEagerlyAndKeepDownloaded }
        return record.isRoot ? .downloadLazily : .inherited
    }

    /// Read by the Finder action rules in Info.plist.
    var userInfo: [AnyHashable: Any]? { ["pinned": pinned ? 1 : 0] }

    var fileSystemFlags: NSFileProviderFileSystemFlags {
        var flags: NSFileProviderFileSystemFlags = [.userReadable, .userWritable]
        if record.isDirectory { flags.insert(.userExecutable) }
        if record.name.hasPrefix(".") { flags.insert(.hidden) }
        return flags
    }
}

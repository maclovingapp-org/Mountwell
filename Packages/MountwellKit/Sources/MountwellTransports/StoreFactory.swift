import Foundation
import MountwellCore

/// Builds the right `RemoteStore` for a saved connection.
public enum StoreFactory {
    public static func make(
        config: ConnectionConfig,
        secret: ConnectionSecret?,
        resumeStore: UploadResumeStore? = nil,
        onHostKey: (@Sendable (String) -> Void)? = nil
    ) throws -> RemoteStore {
        switch config.kind {
        case .s3:
            return try S3Store(config: config, secret: secret ?? ConnectionSecret(), resumeStore: resumeStore)
        case .webdav:
            return try WebDAVStore(config: config, secret: secret)
        case .sftp:
            return try SFTPStore(config: config, secret: secret ?? ConnectionSecret(), onHostKey: onHostKey)
        }
    }
}

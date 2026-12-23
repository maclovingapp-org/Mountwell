import CryptoKit
import Foundation
import MountwellCore

/// Streams a file through hash functions in 1 MB chunks; never reads it whole.
public enum FileHashing {
    public struct Digests: Sendable {
        public var sha256: String
        public var md5: String
        public var md5Base64: String
        public var size: Int64
    }

    public static func digests(of url: URL) throws -> Digests {
        let handle = try FileHandle(forReadingFrom: url)
        defer { try? handle.close() }
        var sha = SHA256()
        var md5 = Insecure.MD5()
        var size: Int64 = 0
        while true {
            try Task.checkCancellation()
            let chunk = try handle.read(upToCount: 1 << 20) ?? Data()
            if chunk.isEmpty { break }
            sha.update(data: chunk)
            md5.update(data: chunk)
            size += Int64(chunk.count)
        }
        let md5Digest = md5.finalize()
        return Digests(sha256: SigV4Signer.hex(sha.finalize()), md5: SigV4Signer.hex(md5Digest),
                       md5Base64: Data(md5Digest).base64EncodedString(), size: size)
    }

    public static func sha256(of url: URL) throws -> String { try digests(of: url).sha256 }
}

/// Where resumable upload state is kept between attempts (the item database).
public protocol UploadResumeStore: Sendable {
    func uploadSession(for path: RemotePath) throws -> ItemDatabase.UploadSession?
    func saveUploadSession(_ session: ItemDatabase.UploadSession, for path: RemotePath) throws
    func removeUploadSession(for path: RemotePath) throws
}

extension ItemDatabase: UploadResumeStore {}

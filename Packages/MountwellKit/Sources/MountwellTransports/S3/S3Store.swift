import CryptoKit
import Foundation
import MountwellCore

/// S3-compatible storage (AWS, MinIO, Backblaze B2, Wasabi, Cloudflare R2, …).
///
/// Folders are key prefixes. An empty folder is a zero-byte `name/` marker object.
public final class S3Store: RemoteStore, @unchecked Sendable {
    public let capabilities = RemoteCapabilities(cheapFolderMove: false, atomicRenameUpload: false, rangeReads: true, realFolders: false)

    let endpoint: URL
    let bucket: String
    let prefix: [String]
    let pathStyle: Bool
    let signer: SigV4Signer
    let http: HTTPClient
    let resumeStore: UploadResumeStore?

    /// Files up to this size go up in one request; larger ones in parts.
    var singlePutLimit: Int64 = 64 * 1024 * 1024
    var minimumPartSize: Int64 = 16 * 1024 * 1024

    public init(config: ConnectionConfig, secret: ConnectionSecret, resumeStore: UploadResumeStore? = nil) throws {
        guard let url = config.url else { throw RemoteError.invalidConfiguration("The endpoint isn't a valid URL.") }
        if config.usesInsecureTransport && !config.isLoopback {
            throw RemoteError.invalidConfiguration("Use https:// for servers other than this Mac.")
        }
        guard let secretKey = secret.password, !secretKey.isEmpty else {
            throw RemoteError.invalidConfiguration("The secret access key is missing.")
        }
        endpoint = url
        bucket = config.bucket.trimmingCharacters(in: .whitespaces)
        prefix = config.rootComponents
        pathStyle = config.pathStyle
        signer = SigV4Signer(accessKey: config.username, secretKey: secretKey, region: config.region)
        http = HTTPClient(origin: url)
        self.resumeStore = resumeStore
    }

    // MARK: - Keys

    private func key(for path: RemotePath, directory: Bool = false) -> String {
        let parts = prefix + path.components
        let joined = parts.joined(separator: "/")
        return directory ? (joined.isEmpty ? "" : joined + "/") : joined
    }

    private func path(forKey key: String) -> RemotePath? {
        var parts = key.split(separator: "/", omittingEmptySubsequences: true).map(String.init)
        guard parts.count >= prefix.count, Array(parts.prefix(prefix.count)) == prefix else { return nil }
        parts.removeFirst(prefix.count)
        guard parts.allSatisfy(RemotePath.isValidName) else { return nil }
        return RemotePath(components: parts)
    }

    // MARK: - Requests

    private func request(method: String, key: String?, query: [(String, String)] = [], headers: [String: String] = [:],
                         payloadHash: String = SigV4Signer.emptyPayloadHash) throws -> URLRequest {
        var components = URLComponents()
        components.scheme = endpoint.scheme
        components.port = endpoint.port
        let basePath = endpoint.path == "/" ? "" : endpoint.path
        var host = endpoint.host ?? ""
        var encodedPath: String
        if pathStyle {
            encodedPath = basePath + "/" + SigV4Signer.encode(bucket, keepSlash: false)
            if let key { encodedPath += "/" + SigV4Signer.encode(key, keepSlash: true) }
        } else {
            host = bucket + "." + host
            encodedPath = basePath + "/" + (key.map { SigV4Signer.encode($0, keepSlash: true) } ?? "")
        }
        components.host = host
        components.percentEncodedPath = encodedPath
        if !query.isEmpty {
            components.percentEncodedQuery = query
                .map { "\(SigV4Signer.encode($0.0, keepSlash: false))=\(SigV4Signer.encode($0.1, keepSlash: false))" }
                .joined(separator: "&")
        }
        guard let url = components.url else { throw RemoteError.invalidConfiguration("The endpoint isn't a valid URL.") }
        let hostHeader = endpoint.port.map { "\(host):\($0)" } ?? host
        let signed = signer.sign(method: method, host: hostHeader, encodedPath: encodedPath, query: query, headers: headers,
                                 payloadHash: payloadHash, date: Date())
        var request = URLRequest(url: url)
        request.httpMethod = method
        for (k, v) in signed.headers { request.setValue(v, forHTTPHeaderField: k) }
        return request
    }

    private func check(_ response: HTTPClient.Response) throws {
        guard !(200..<300).contains(response.status) else { return }
        throw Self.error(from: response)
    }

    static func error(from response: HTTPClient.Response) -> RemoteError {
        let code = XMLElementNode.parse(response.body)?.value("Code") ?? ""
        switch code {
        case "InvalidAccessKeyId", "SignatureDoesNotMatch", "AuthorizationHeaderMalformed", "ExpiredToken", "InvalidToken":
            return .unauthorized
        case "AccessDenied", "AllAccessDisabled": return .forbidden
        case "NoSuchKey", "NoSuchBucket", "NoSuchUpload": return .notFound
        case "EntityTooLarge", "QuotaExceeded": return .insufficientSpace
        case "SlowDown", "ServiceUnavailable", "InternalError": return .server(status: max(response.status, 500), message: code)
        default:
            return HTTPClient.error(forStatus: response.status, body: response.body) ?? .server(status: response.status, message: code)
        }
    }

    // MARK: - RemoteStore

    public func validate() async throws {
        let req = try request(method: "GET", key: nil, query: [("list-type", "2"), ("max-keys", "1"), ("prefix", key(for: .root, directory: true))])
        let response = try await http.data(req)
        if response.status == 404 { throw RemoteError.invalidConfiguration("The bucket doesn't exist on this server.") }
        try check(response)
    }

    struct ListPage {
        var files: [RemoteEntry] = []
        var folders: [RemoteEntry] = []
        var keys: [String] = []
        var nextToken: String?
    }

    private func listPage(prefix listPrefix: String, delimiter: Bool, token: String?) async throws -> ListPage {
        var query: [(String, String)] = [("list-type", "2"), ("prefix", listPrefix), ("max-keys", "1000")]
        if delimiter { query.append(("delimiter", "/")) }
        if let token { query.append(("continuation-token", token)) }
        let response = try await http.data(try request(method: "GET", key: nil, query: query))
        try check(response)
        guard let root = XMLElementNode.parse(response.body), root.name == "ListBucketResult" else {
            throw RemoteError.protocolError("Unreadable bucket listing")
        }
        var page = ListPage()
        for item in root.all("Contents") {
            guard let key = item.child("Key")?.text else { continue }
            page.keys.append(key)
            if key == listPrefix { continue } // the folder's own marker
            if key.hasSuffix("/") {
                // A folder marker for a deeper folder (only in recursive listings) or an odd key.
                if delimiter, let p = path(forKey: key) { page.folders.append(RemoteEntry(path: p, isDirectory: true)) }
                continue
            }
            guard let p = path(forKey: key) else { continue }
            let etag = item.value("ETag").map { $0.trimmingCharacters(in: CharacterSet(charactersIn: "\"")) }
            page.files.append(RemoteEntry(path: p, isDirectory: false, size: Int64(item.value("Size") ?? "0") ?? 0,
                                          modified: HTTPDate.parse(item.value("LastModified")), etag: etag))
        }
        for common in root.all("CommonPrefixes") {
            guard let p = (common.child("Prefix")?.text).flatMap(path(forKey:)) else { continue }
            page.folders.append(RemoteEntry(path: p, isDirectory: true))
        }
        if root.value("IsTruncated") == "true" {
            // Part of a listing must never pass for all of it: the missing files would look deleted.
            guard let next = root.value("NextContinuationToken"), !next.isEmpty, next != token else {
                throw RemoteError.protocolError("Incomplete bucket listing")
            }
            page.nextToken = next
        }
        return page
    }

    public func list(_ directory: RemotePath) async throws -> [RemoteEntry] {
        let listPrefix = key(for: directory, directory: true)
        var token: String?
        var entries: [String: RemoteEntry] = [:]
        var sawAnything = directory.isRoot
        repeat {
            try Task.checkCancellation()
            let page = try await listPage(prefix: listPrefix, delimiter: true, token: token)
            if !page.keys.isEmpty || !page.folders.isEmpty { sawAnything = true }
            for folder in page.folders where folder.path.parent == directory { entries[folder.name] = folder }
            for file in page.files where file.path.parent == directory {
                // A file and a folder with the same name can't both show in Finder; the folder wins.
                if entries[file.name]?.isDirectory == true { continue }
                entries[file.name] = file
            }
            token = page.nextToken
        } while token != nil
        if !sawAnything { throw RemoteError.notFound }
        return entries.values.sorted { $0.path < $1.path }
    }

    public func stat(_ path: RemotePath) async throws -> RemoteEntry {
        if path.isRoot { return RemoteEntry(path: .root, isDirectory: true) }
        let response = try await http.data(try request(method: "HEAD", key: key(for: path)))
        if (200..<300).contains(response.status) {
            return RemoteEntry(path: path, isDirectory: false, size: Int64(response.header("Content-Length") ?? "0") ?? 0,
                               modified: HTTPDate.parse(response.header("Last-Modified")),
                               etag: response.header("ETag")?.trimmingCharacters(in: CharacterSet(charactersIn: "\"")))
        }
        guard response.status == 404 else { throw Self.error(from: response) }
        // Maybe a folder: any key under it?
        let page = try await listPage(prefix: key(for: path, directory: true), delimiter: true, token: nil)
        if !page.keys.isEmpty || !page.folders.isEmpty { return RemoteEntry(path: path, isDirectory: true) }
        throw RemoteError.notFound
    }

    public func download(_ path: RemotePath, to destination: URL, range: Range<Int64>?, progress: TransferProgress?) async throws {
        var headers: [String: String] = [:]
        if let range { headers["Range"] = "bytes=\(range.lowerBound)-\(range.upperBound - 1)" }
        var (temp, response) = try await http.download(try request(method: "GET", key: key(for: path), headers: headers), progress: progress)
        if (200..<300).contains(response.status), response.isCompressed {
            // Stored with `Content-Encoding: gzip`, which URLSession has just unpacked. Ask again without the label, so
            // the Mac gets the bytes the server has.
            try? FileManager.default.removeItem(at: temp)
            let plain = try request(method: "GET", key: key(for: path), query: [("response-content-encoding", "identity")], headers: headers)
            (temp, response) = try await http.download(plain, progress: progress)
            if (200..<300).contains(response.status), response.isCompressed {
                try? FileManager.default.removeItem(at: temp)
                throw RemoteError.protocolError("compressed object")
            }
        }
        guard (200..<300).contains(response.status) else { throw Self.error(from: response) }
        defer { try? FileManager.default.removeItem(at: temp) }
        if let range, response.status == 206 {
            try FileCopy.write(temp, into: destination, at: range.lowerBound)
        } else {
            try FileCopy.place(temp, at: destination)
        }
    }

    public func upload(from source: URL, to path: RemotePath, progress: TransferProgress?) async throws -> RemoteEntry {
        let localKey = try FileCopy.localKey(of: source)
        let size = try FileCopy.size(of: source)
        if size <= singlePutLimit {
            let digests = try FileHashing.digests(of: source)
            var req = try request(method: "PUT", key: key(for: path),
                                  headers: ["Content-MD5": digests.md5Base64, "Content-Type": "application/octet-stream"],
                                  payloadHash: digests.sha256)
            req.setValue(String(size), forHTTPHeaderField: "Content-Length")
            let response = try await http.upload(req, fromFile: source, progress: progress)
            try check(response)
            guard try FileCopy.localKey(of: source) == localKey else { throw RemoteError.localFileChanged }
            let etag = response.header("ETag")?.trimmingCharacters(in: CharacterSet(charactersIn: "\""))
            if let etag, etag.count == 32, etag.lowercased() != digests.md5 { throw RemoteError.checksumMismatch }
            return try await statAfterWrite(path, fallbackSize: size, etag: etag)
        }
        return try await multipartUpload(from: source, to: path, size: size, localKey: localKey, progress: progress)
    }

    private func statAfterWrite(_ path: RemotePath, fallbackSize: Int64, etag: String?) async throws -> RemoteEntry {
        if let entry = try? await stat(path), !entry.isDirectory { return entry }
        return RemoteEntry(path: path, isDirectory: false, size: fallbackSize, modified: Date(), etag: etag)
    }

    private func multipartUpload(from source: URL, to path: RemotePath, size: Int64, localKey: String, progress: TransferProgress?) async throws -> RemoteEntry {
        let objectKey = key(for: path)
        // At most 10,000 parts.
        var partSize = minimumPartSize
        while (size + partSize - 1) / partSize > 10_000 { partSize *= 2 }
        let partCount = Int((size + partSize - 1) / partSize)

        var session = try resumeStore?.uploadSession(for: path)
        if let existing = session, existing.localKey != localKey {
            await abortMultipart(key: objectKey, uploadID: existing.uploadID)
            try resumeStore?.removeUploadSession(for: path)
            session = nil
        }
        if session == nil {
            let response = try await http.data(try request(method: "POST", key: objectKey, query: [("uploads", "")],
                                                           headers: ["Content-Type": "application/octet-stream"]))
            try check(response)
            guard let uploadID = XMLElementNode.parse(response.body)?.value("UploadId") else {
                throw RemoteError.protocolError("No upload ID")
            }
            session = ItemDatabase.UploadSession(uploadID: uploadID, localKey: localKey, parts: [])
            try resumeStore?.saveUploadSession(session!, for: path)
        }
        guard var current = session else { throw RemoteError.protocolError("No upload session") }

        let handle = try FileHandle(forReadingFrom: source)
        defer { try? handle.close() }
        var done = Set(current.parts.map(\.number))
        var bytesBefore = Int64(done.count) * partSize
        progress?(min(bytesBefore, size))
        for number in 1...partCount where !done.contains(number) {
            try Task.checkCancellation()
            let offset = Int64(number - 1) * partSize
            try handle.seek(toOffset: UInt64(offset))
            let length = Int(min(partSize, size - offset))
            guard let data = try handle.read(upToCount: length), data.count == length else { throw RemoteError.localFileChanged }
            let hash = SigV4Signer.hex(SHA256.hash(data: data))
            let md5 = Data(Insecure.MD5.hash(data: data)).base64EncodedString()
            let req = try request(method: "PUT", key: objectKey,
                                  query: [("partNumber", String(number)), ("uploadId", current.uploadID)],
                                  headers: ["Content-MD5": md5], payloadHash: hash)
            let base = bytesBefore
            let response: HTTPClient.Response
            do {
                response = try await http.upload(req, data: data, progress: { sent in progress?(base + sent) })
            } catch {
                throw error
            }
            if response.status == 404 {
                // The server forgot the upload (expired); start over next time.
                try resumeStore?.removeUploadSession(for: path)
                throw RemoteError.server(status: 404, message: "Upload expired")
            }
            try check(response)
            guard let etag = response.header("ETag") else { throw RemoteError.protocolError("No part ETag") }
            current.parts.append(.init(number: number, etag: etag))
            done.insert(number)
            try resumeStore?.saveUploadSession(current, for: path)
            bytesBefore += Int64(length)
            progress?(bytesBefore)
        }
        guard try FileCopy.localKey(of: source) == localKey else {
            await abortMultipart(key: objectKey, uploadID: current.uploadID)
            try resumeStore?.removeUploadSession(for: path)
            throw RemoteError.localFileChanged
        }

        let body = "<CompleteMultipartUpload>" + current.parts.sorted { $0.number < $1.number }.map {
            "<Part><PartNumber>\($0.number)</PartNumber><ETag>\(Self.xmlEscape($0.etag))</ETag></Part>"
        }.joined() + "</CompleteMultipartUpload>"
        let bodyData = Data(body.utf8)
        let req = try request(method: "POST", key: objectKey, query: [("uploadId", current.uploadID)],
                              headers: ["Content-Type": "application/xml"], payloadHash: SigV4Signer.hex(SHA256.hash(data: bodyData)))
        let response = try await http.data(req, body: bodyData)
        try check(response)
        // S3 can answer 200 with an error document.
        if let root = XMLElementNode.parse(response.body), root.name == "Error" {
            throw Self.error(from: HTTPClient.Response(status: 500, headers: [:], body: response.body))
        }
        try resumeStore?.removeUploadSession(for: path)
        return try await statAfterWrite(path, fallbackSize: size, etag: nil)
    }

    private func abortMultipart(key: String, uploadID: String) async {
        guard let req = try? request(method: "DELETE", key: key, query: [("uploadId", uploadID)]) else { return }
        _ = try? await http.data(req)
    }

    public func createDirectory(_ path: RemotePath) async throws -> RemoteEntry {
        try await requireNothing(at: path)
        let req = try request(method: "PUT", key: key(for: path, directory: true))
        let response = try await http.data(req, body: Data())
        try check(response)
        return RemoteEntry(path: path, isDirectory: true)
    }

    public func move(_ from: RemotePath, to: RemotePath, isDirectory: Bool) async throws -> RemoteEntry {
        try await requireNothing(at: to)
        if !isDirectory {
            try await copyObject(from: key(for: from), to: key(for: to))
            try await deleteKey(key(for: from))
            return try await stat(to)
        }
        // Folders: copy every object under the prefix, then delete the originals.
        let sourcePrefix = key(for: from, directory: true)
        let destPrefix = key(for: to, directory: true)
        let keys = try await allKeys(under: sourcePrefix)
        guard !keys.isEmpty else { throw RemoteError.notFound }
        for k in keys {
            try Task.checkCancellation()
            try await copyObject(from: k, to: destPrefix + k.dropFirst(sourcePrefix.count))
        }
        try await deleteKeys(keys)
        return RemoteEntry(path: to, isDirectory: true)
    }

    /// Throws `alreadyExists` when something is at `path`, and any other error when that couldn't be checked.
    private func requireNothing(at path: RemotePath) async throws {
        do { _ = try await stat(path) } catch RemoteError.notFound { return }
        throw RemoteError.alreadyExists
    }

    private func copyObject(from source: String, to destination: String) async throws {
        let copySource = "/" + SigV4Signer.encode(bucket, keepSlash: false) + "/" + SigV4Signer.encode(source, keepSlash: true)
        let req = try request(method: "PUT", key: destination, headers: ["x-amz-copy-source": copySource])
        let response = try await http.data(req, body: Data())
        if response.status == 400, (XMLElementNode.parse(response.body)?.value("Code") ?? "") == "InvalidRequest" {
            throw RemoteError.invalidConfiguration("S3 can't rename a file over 5 GB in one step. Copy it to the new name instead.")
        }
        try check(response)
        if let root = XMLElementNode.parse(response.body), root.name == "Error" {
            throw Self.error(from: HTTPClient.Response(status: 500, headers: [:], body: response.body))
        }
    }

    private func allKeys(under listPrefix: String) async throws -> [String] {
        var keys: [String] = []
        var token: String?
        repeat {
            let page = try await listPage(prefix: listPrefix, delimiter: false, token: token)
            keys += page.keys
            token = page.nextToken
        } while token != nil
        return keys
    }

    private func deleteKey(_ key: String) async throws {
        let response = try await http.data(try request(method: "DELETE", key: key))
        if response.status == 404 { return }
        try check(response)
    }

    private func deleteKeys(_ keys: [String]) async throws {
        var start = 0
        while start < keys.count {
            let batch = keys[start..<min(start + 1000, keys.count)]
            start += batch.count
            let body = "<Delete><Quiet>true</Quiet>" + batch.map { "<Object><Key>\(Self.xmlEscape($0))</Key></Object>" }.joined() + "</Delete>"
            let data = Data(body.utf8)
            let md5 = Data(Insecure.MD5.hash(data: data)).base64EncodedString()
            let req = try request(method: "POST", key: nil, query: [("delete", "")],
                                  headers: ["Content-MD5": md5, "Content-Type": "application/xml"],
                                  payloadHash: SigV4Signer.hex(SHA256.hash(data: data)))
            let response = try await http.data(req, body: data)
            if response.status == 501 || response.status == 405 {
                // Some S3-compatible servers lack multi-object delete.
                for k in batch { try await deleteKey(k) }
                continue
            }
            try check(response)
            if let root = XMLElementNode.parse(response.body), !root.all("Error").isEmpty {
                throw RemoteError.server(status: 500, message: "Some objects couldn't be deleted")
            }
        }
    }

    public func delete(_ path: RemotePath, isDirectory: Bool) async throws {
        if !isDirectory {
            try await deleteKey(key(for: path))
            return
        }
        let keys = try await allKeys(under: key(for: path, directory: true))
        try await deleteKeys(keys)
    }

    public func spaceInfo() async throws -> SpaceInfo? { nil }

    static func xmlEscape(_ s: String) -> String {
        s.replacingOccurrences(of: "&", with: "&amp;").replacingOccurrences(of: "<", with: "&lt;")
            .replacingOccurrences(of: ">", with: "&gt;").replacingOccurrences(of: "\"", with: "&quot;")
    }
}

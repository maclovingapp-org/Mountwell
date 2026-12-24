import Foundation
import MountwellCore

/// WebDAV shares (Nextcloud, ownCloud, Apache mod_dav, NAS boxes, …).
public final class WebDAVStore: RemoteStore, @unchecked Sendable {
    public let capabilities = RemoteCapabilities(cheapFolderMove: true, atomicRenameUpload: true, rangeReads: true, realFolders: true)

    let base: URL
    let baseComponents: [String]
    let authorization: String?
    let http: HTTPClient

    public init(config: ConnectionConfig, secret: ConnectionSecret?) throws {
        guard let url = config.url else { throw RemoteError.invalidConfiguration("The share isn't a valid URL.") }
        if config.usesInsecureTransport && !config.isLoopback {
            throw RemoteError.invalidConfiguration("Use https:// for servers other than this Mac.")
        }
        base = url
        baseComponents = url.path.split(separator: "/").map(String.init)
        let password = secret?.password ?? ""
        if !config.username.isEmpty {
            authorization = "Basic " + Data("\(config.username):\(password)".utf8).base64EncodedString()
            http = HTTPClient(credential: URLCredential(user: config.username, password: password, persistence: .forSession), origin: url)
        } else {
            authorization = nil
            http = HTTPClient(origin: url)
        }
    }

    // MARK: - URLs

    private func encodedPath(for path: RemotePath, directory: Bool) -> String {
        let parts = baseComponents + path.components
        var encoded = "/" + parts.map { SigV4Signer.encode($0, keepSlash: false) }.joined(separator: "/")
        if directory && !encoded.hasSuffix("/") { encoded += "/" }
        return encoded
    }

    private func url(for path: RemotePath, directory: Bool) -> URL {
        var components = URLComponents()
        components.scheme = base.scheme
        components.host = base.host
        components.port = base.port
        components.percentEncodedPath = encodedPath(for: path, directory: directory)
        return components.url ?? base
    }

    private func request(_ method: String, _ path: RemotePath, directory: Bool = false, headers: [String: String] = [:]) -> URLRequest {
        var request = URLRequest(url: url(for: path, directory: directory))
        request.httpMethod = method
        if let authorization { request.setValue(authorization, forHTTPHeaderField: "Authorization") }
        for (k, v) in headers { request.setValue(v, forHTTPHeaderField: k) }
        return request
    }

    private func check(_ response: HTTPClient.Response) throws {
        if let error = HTTPClient.error(forStatus: response.status, body: response.body) { throw error }
    }

    // MARK: - PROPFIND

    private static let propfindBody = Data("""
    <?xml version="1.0" encoding="utf-8"?>
    <d:propfind xmlns:d="DAV:" xmlns:oc="http://owncloud.org/ns">
      <d:prop>
        <d:resourcetype/><d:getcontentlength/><d:getlastmodified/><d:getetag/><oc:fileid/>
      </d:prop>
    </d:propfind>
    """.utf8)

    private func propfind(_ path: RemotePath, depth: String, directoryHint: Bool) async throws -> [RemoteEntry] {
        let req = request("PROPFIND", path, directory: directoryHint, headers: ["Depth": depth, "Content-Type": "application/xml; charset=utf-8"])
        let response = try await http.data(req, body: Self.propfindBody)
        if response.status == 207 {
            return try parseMultistatus(response.body)
        }
        try check(response)
        throw RemoteError.protocolError("PROPFIND answered \(response.status)")
    }

    func parseMultistatus(_ data: Data) throws -> [RemoteEntry] {
        guard let root = XMLElementNode.parse(data), root.name == "multistatus" else {
            throw RemoteError.protocolError("Unreadable folder listing")
        }
        var entries: [RemoteEntry] = []
        for response in root.all("response") {
            guard let href = response.value("href"), let path = remotePath(fromHref: href) else { continue }
            // Use the propstat with a 200 status.
            let okProps = response.all("propstat").first { ($0.value("status") ?? "").contains(" 200") }?.child("prop")
            guard let prop = okProps else { continue }
            let isDirectory = prop.child("resourcetype")?.child("collection") != nil
            let size = Int64(prop.value("getcontentlength") ?? "") ?? 0
            let modified = HTTPDate.parse(prop.value("getlastmodified"))
            let etag = prop.value("getetag").map { $0.replacingOccurrences(of: "\"", with: "").replacingOccurrences(of: "W/", with: "") }
            let fileID = prop.value("fileid").flatMap { $0.isEmpty ? nil : $0 }
            entries.append(RemoteEntry(path: path, isDirectory: isDirectory, size: isDirectory ? 0 : size, modified: modified,
                                       etag: isDirectory ? nil : etag, serverID: fileID))
        }
        return entries
    }

    func remotePath(fromHref href: String) -> RemotePath? {
        var pathPart = href
        if let url = URL(string: href), url.scheme != nil { pathPart = url.path(percentEncoded: true) }
        let decoded = pathPart.split(separator: "/").map { String($0).removingPercentEncoding ?? String($0) }
        guard decoded.count >= baseComponents.count, Array(decoded.prefix(baseComponents.count)) == baseComponents else { return nil }
        let rest = Array(decoded.dropFirst(baseComponents.count))
        guard rest.allSatisfy(RemotePath.isValidName) else { return nil }
        return RemotePath(components: rest)
    }

    // MARK: - RemoteStore

    public func validate() async throws {
        let entries = try await propfind(.root, depth: "0", directoryHint: true)
        guard let root = entries.first, root.isDirectory else {
            throw RemoteError.invalidConfiguration("That address isn't a WebDAV folder.")
        }
    }

    public func list(_ directory: RemotePath) async throws -> [RemoteEntry] {
        let entries = try await propfind(directory, depth: "1", directoryHint: true)
        // A folder's listing always includes the folder itself. Without it, the answer wasn't understood; that isn't
        // "the folder is gone".
        guard !entries.isEmpty else { throw RemoteError.protocolError("Unreadable folder listing") }
        return entries.filter { $0.path != directory && $0.path.parent == directory }.sorted { $0.path < $1.path }
    }

    public func stat(_ path: RemotePath) async throws -> RemoteEntry {
        let entries = try await propfind(path, depth: "0", directoryHint: false)
        guard let entry = entries.first(where: { $0.path == path }) ?? entries.first else { throw RemoteError.notFound }
        return RemoteEntry(path: path, isDirectory: entry.isDirectory, size: entry.size, modified: entry.modified, etag: entry.etag, serverID: entry.serverID)
    }

    public func download(_ path: RemotePath, to destination: URL, range: Range<Int64>?, progress: TransferProgress?) async throws {
        var headers: [String: String] = [:]
        if let range { headers["Range"] = "bytes=\(range.lowerBound)-\(range.upperBound - 1)" }
        let (temp, response) = try await http.download(request("GET", path, headers: headers), progress: progress)
        try check(response)
        defer { try? FileManager.default.removeItem(at: temp) }
        if let range, response.status == 206 {
            try FileCopy.write(temp, into: destination, at: range.lowerBound)
        } else {
            try FileCopy.place(temp, at: destination)
        }
    }

    public func upload(from source: URL, to path: RemotePath, progress: TransferProgress?) async throws -> RemoteEntry {
        let localKey = try FileCopy.localKey(of: source)
        // Upload under a hidden temporary name, then move it over the real one in a single step.
        let tempName = ".\(path.name.prefix(80)).mountwell-\(UUID().uuidString.prefix(8)).part"
        let tempPath = path.parent.appending(tempName)
        var put = request("PUT", tempPath, headers: ["Content-Type": "application/octet-stream"])
        put.setValue(String(try FileCopy.size(of: source)), forHTTPHeaderField: "Content-Length")
        let response = try await http.upload(put, fromFile: source, progress: progress)
        try check(response)
        guard try FileCopy.localKey(of: source) == localKey else {
            _ = try? await http.data(request("DELETE", tempPath))
            throw RemoteError.localFileChanged
        }
        let move = request("MOVE", tempPath, headers: ["Destination": url(for: path, directory: false).absoluteString, "Overwrite": "T"])
        let moved = try await http.data(move)
        if !(200..<300).contains(moved.status) {
            _ = try? await http.data(request("DELETE", tempPath))
            try check(moved)
        }
        return try await stat(path)
    }

    public func createDirectory(_ path: RemotePath) async throws -> RemoteEntry {
        let response = try await http.data(request("MKCOL", path, directory: true))
        if response.status == 405 { throw RemoteError.alreadyExists }
        try check(response)
        return (try? await stat(path)) ?? RemoteEntry(path: path, isDirectory: true)
    }

    public func move(_ from: RemotePath, to: RemotePath, isDirectory: Bool) async throws -> RemoteEntry {
        let destination = url(for: to, directory: isDirectory).absoluteString
        let response = try await http.data(request("MOVE", from, directory: isDirectory, headers: ["Destination": destination, "Overwrite": "F"]))
        if response.status == 412 { throw RemoteError.alreadyExists }
        try check(response)
        return try await stat(to)
    }

    public func delete(_ path: RemotePath, isDirectory: Bool) async throws {
        let response = try await http.data(request("DELETE", path, directory: isDirectory))
        if response.status == 404 { return }
        try check(response)
    }

    public func spaceInfo() async throws -> SpaceInfo? {
        let body = Data("""
        <?xml version="1.0" encoding="utf-8"?>
        <d:propfind xmlns:d="DAV:"><d:prop><d:quota-used-bytes/><d:quota-available-bytes/></d:prop></d:propfind>
        """.utf8)
        let response = try await http.data(request("PROPFIND", .root, directory: true, headers: ["Depth": "0", "Content-Type": "application/xml"]), body: body)
        guard response.status == 207, let root = XMLElementNode.parse(response.body) else { return nil }
        let used = root.descendants("quota-used-bytes").first.flatMap { Int64($0.text.trimmingCharacters(in: .whitespaces)) }
        let available = root.descendants("quota-available-bytes").first.flatMap { Int64($0.text.trimmingCharacters(in: .whitespaces)) }
        if used == nil && available == nil { return nil }
        return SpaceInfo(usedBytes: used, availableBytes: available.flatMap { $0 >= 0 ? $0 : nil })
    }
}

import Foundation
import MountwellCore

/// A thin URLSession wrapper: streams to and from files, reports progress, maps errors.
final class HTTPClient: Sendable {
    let session: URLSession

    /// `credential` answers Digest and other challenges the preemptive Basic header doesn't cover, and only from
    /// `origin`, the server the person entered.
    init(timeout: TimeInterval = 60, credential: URLCredential? = nil, origin: URL) {
        let config = URLSessionConfiguration.ephemeral
        config.timeoutIntervalForRequest = timeout
        config.timeoutIntervalForResource = 7 * 24 * 3600
        config.waitsForConnectivity = false
        config.httpMaximumConnectionsPerHost = 6
        config.requestCachePolicy = .reloadIgnoringLocalCacheData
        config.urlCache = nil
        config.httpCookieStorage = nil
        session = URLSession(configuration: config, delegate: SessionDelegate(credential: credential, origin: origin), delegateQueue: nil)
    }

    deinit { session.invalidateAndCancel() }

    struct Response: Sendable {
        var status: Int
        var headers: [String: String]
        var body: Data

        /// The body came with a compression label, so URLSession unpacked it.
        var isCompressed: Bool {
            let encoding = header("Content-Encoding")?.lowercased() ?? ""
            return ["gzip", "deflate", "br", "zstd"].contains { encoding.contains($0) }
        }

        func header(_ name: String) -> String? {
            headers.first { $0.key.caseInsensitiveCompare(name) == .orderedSame }?.value
        }
    }

    /// Small requests whose answers fit in memory (listings, metadata).
    func data(_ request: URLRequest, body: Data? = nil) async throws -> Response {
        do {
            let (data, response): (Data, URLResponse)
            if let body {
                (data, response) = try await session.upload(for: request, from: body)
            } else {
                (data, response) = try await session.data(for: request)
            }
            return try Self.wrap(response, body: data)
        } catch {
            throw Self.map(error)
        }
    }

    /// Streams a response body to a temporary file the caller then owns.
    func download(_ request: URLRequest, progress: TransferProgress?) async throws -> (URL, Response) {
        let delegate = ProgressDelegate(progress: progress)
        do {
            let (url, response) = try await session.download(for: request, delegate: delegate)
            let wrapped = try Self.wrap(response, body: Data())
            if !(200..<300).contains(wrapped.status) {
                let body = (try? Data(contentsOf: url, options: .alwaysMapped).prefix(4096)) ?? Data()
                try? FileManager.default.removeItem(at: url)
                return (url, Response(status: wrapped.status, headers: wrapped.headers, body: Data(body)))
            }
            // Move it somewhere we control before URLSession cleans it up.
            let kept = FileManager.default.temporaryDirectory.appendingPathComponent("mw-dl-\(UUID().uuidString)")
            try FileManager.default.moveItem(at: url, to: kept)
            return (kept, wrapped)
        } catch {
            throw Self.map(error)
        }
    }

    /// Streams a request body from a file.
    func upload(_ request: URLRequest, fromFile file: URL, progress: TransferProgress?) async throws -> Response {
        let delegate = ProgressDelegate(progress: progress)
        do {
            let (data, response) = try await session.upload(for: request, fromFile: file, delegate: delegate)
            return try Self.wrap(response, body: data)
        } catch {
            throw Self.map(error)
        }
    }

    /// Uploads an in-memory part (multipart chunks are bounded, so memory stays bounded).
    func upload(_ request: URLRequest, data: Data, progress: TransferProgress?) async throws -> Response {
        let delegate = ProgressDelegate(progress: progress)
        do {
            let (body, response) = try await session.upload(for: request, from: data, delegate: delegate)
            return try Self.wrap(response, body: body)
        } catch {
            throw Self.map(error)
        }
    }

    private static func wrap(_ response: URLResponse, body: Data) throws -> Response {
        guard let http = response as? HTTPURLResponse else { throw RemoteError.protocolError("Not an HTTP response") }
        var headers: [String: String] = [:]
        for (key, value) in http.allHeaderFields {
            if let k = key as? String, let v = value as? String { headers[k] = v }
        }
        return Response(status: http.statusCode, headers: headers, body: body)
    }

    static func map(_ error: Error) -> Error {
        if error is RemoteError { return error }
        if error is CancellationError { return RemoteError.cancelled }
        if let urlError = error as? URLError {
            switch urlError.code {
            case .cancelled: return RemoteError.cancelled
            case .timedOut: return RemoteError.timedOut
            case .userAuthenticationRequired: return RemoteError.unauthorized
            case .notConnectedToInternet, .networkConnectionLost, .cannotConnectToHost, .cannotFindHost,
                 .dnsLookupFailed, .internationalRoamingOff, .dataNotAllowed, .secureConnectionFailed,
                 .serverCertificateUntrusted, .serverCertificateHasBadDate, .serverCertificateNotYetValid,
                 .serverCertificateHasUnknownRoot, .clientCertificateRejected, .cannotLoadFromNetwork:
                return RemoteError.unreachable(urlError.code.rawValue.description)
            default:
                return RemoteError.unreachable(urlError.code.rawValue.description)
            }
        }
        let ns = error as NSError
        if ns.domain == NSPOSIXErrorDomain, ns.code == Int(ENOSPC) { return RemoteError.insufficientSpace }
        return RemoteError.protocolError(ns.domain + " \(ns.code)")
    }

    /// Maps an HTTP status to a RemoteError (nil for success).
    static func error(forStatus status: Int, body: Data) -> RemoteError? {
        switch status {
        case 200..<300: return nil
        case 401: return .unauthorized
        case 403: return .forbidden
        case 404, 410: return .notFound
        case 405: return .server(status: status, message: "Not allowed")
        case 409: return .notFound // WebDAV: a parent folder is missing
        case 412: return .alreadyExists
        case 413, 507: return .insufficientSpace
        case 423: return .forbidden
        default:
            let message = String(data: body.prefix(512), encoding: .utf8) ?? ""
            return .server(status: status, message: message)
        }
    }
}

/// Scheme, host and port: where a connection's sign-in details may be sent.
struct HTTPOrigin: Equatable, Sendable {
    let scheme: String
    let host: String
    let port: Int

    init(scheme: String?, host: String?, port: Int?) {
        self.scheme = scheme?.lowercased() ?? ""
        self.host = (host ?? "").lowercased().trimmingCharacters(in: CharacterSet(charactersIn: "[]"))
        self.port = port ?? (self.scheme == "http" ? 80 : 443)
    }

    init(_ url: URL) { self.init(scheme: url.scheme, host: url.host, port: url.port) }

    /// The request to follow a redirect with, or nil to refuse it.
    /// Another server never gets the sign-in details, and a redirect never drops from https to http.
    func redirected(_ request: URLRequest) -> URLRequest? {
        guard let url = request.url else { return nil }
        if HTTPOrigin(url) == self { return request }
        guard url.scheme?.lowercased() == "https" else { return nil }
        var clean = request
        for header in ["Authorization", "x-amz-security-token"] { clean.setValue(nil, forHTTPHeaderField: header) }
        return clean
    }
}

/// Answers server authentication challenges with the connection's credential, once per task, and checks redirects.
private final class SessionDelegate: NSObject, URLSessionTaskDelegate, @unchecked Sendable {
    let credential: URLCredential?
    let origin: HTTPOrigin

    init(credential: URLCredential?, origin: URL) {
        self.credential = credential
        self.origin = HTTPOrigin(origin)
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
                    newRequest request: URLRequest) async -> URLRequest? {
        origin.redirected(request)
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, didReceive challenge: URLAuthenticationChallenge) async -> (URLSession.AuthChallengeDisposition, URLCredential?) {
        switch challenge.protectionSpace.authenticationMethod {
        case NSURLAuthenticationMethodHTTPBasic, NSURLAuthenticationMethodHTTPDigest, NSURLAuthenticationMethodNTLM:
            // A second failure means the credential is wrong: let the 401 through so it is reported as such.
            let space = challenge.protectionSpace
            guard let credential, challenge.previousFailureCount == 0, !space.isProxy(),
                  HTTPOrigin(scheme: space.protocol, host: space.host, port: space.port) == origin else {
                return (.performDefaultHandling, nil)
            }
            return (.useCredential, credential)
        default:
            return (.performDefaultHandling, nil)
        }
    }
}

/// Reports bytes sent or received for one task.
private final class ProgressDelegate: NSObject, URLSessionTaskDelegate, URLSessionDownloadDelegate, @unchecked Sendable {
    let progress: TransferProgress?

    init(progress: TransferProgress?) {
        self.progress = progress
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, didSendBodyData bytesSent: Int64, totalBytesSent: Int64, totalBytesExpectedToSend: Int64) {
        progress?(totalBytesSent)
    }

    func urlSession(_ session: URLSession, downloadTask: URLSessionDownloadTask, didWriteData bytesWritten: Int64, totalBytesWritten: Int64, totalBytesExpectedToWrite: Int64) {
        progress?(totalBytesWritten)
    }

    func urlSession(_ session: URLSession, downloadTask: URLSessionDownloadTask, didFinishDownloadingTo location: URL) {
        // Handled by the async API.
    }
}

enum FileCopy {
    /// Copies `source` into `destination` at `offset`, in 1 MB chunks. Creates `destination` if needed.
    static func write(_ source: URL, into destination: URL, at offset: Int64) throws {
        if !FileManager.default.fileExists(atPath: destination.path) {
            FileManager.default.createFile(atPath: destination.path, contents: nil)
        }
        let reader = try FileHandle(forReadingFrom: source)
        defer { try? reader.close() }
        let writer = try FileHandle(forWritingTo: destination)
        defer { try? writer.close() }
        try writer.seek(toOffset: UInt64(offset))
        while true {
            let chunk = try reader.read(upToCount: 1 << 20) ?? Data()
            if chunk.isEmpty { break }
            try writer.write(contentsOf: chunk)
        }
    }

    /// Places a downloaded temp file at `destination` (replacing it) without copying when possible.
    static func place(_ temp: URL, at destination: URL) throws {
        let fm = FileManager.default
        if fm.fileExists(atPath: destination.path) { try fm.removeItem(at: destination) }
        do {
            try fm.moveItem(at: temp, to: destination)
        } catch {
            // Different volume: copy instead.
            try fm.copyItem(at: temp, to: destination)
            try? fm.removeItem(at: temp)
        }
    }

    static func size(of url: URL) throws -> Int64 {
        let values = try url.resourceValues(forKeys: [.fileSizeKey, .totalFileSizeKey])
        return Int64(values.fileSize ?? values.totalFileSize ?? 0)
    }

    /// Identifies a local file's current content cheaply (size and modification time), for resuming uploads.
    static func localKey(of url: URL) throws -> String {
        let values = try url.resourceValues(forKeys: [.fileSizeKey, .contentModificationDateKey])
        let size = values.fileSize ?? 0
        let mtime = values.contentModificationDate?.timeIntervalSince1970 ?? 0
        return "\(size)-\(Int64(mtime * 1000))"
    }
}

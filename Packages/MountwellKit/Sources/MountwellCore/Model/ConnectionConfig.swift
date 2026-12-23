import Foundation

public enum RemoteKind: String, Codable, Sendable, CaseIterable, Identifiable {
    case s3
    case sftp
    case webdav

    public var id: String { rawValue }

    public var displayName: String {
        switch self {
        case .s3: return "S3"
        case .sftp: return "SFTP"
        case .webdav: return "WebDAV"
        }
    }

    public var longName: String {
        switch self {
        case .s3: return "S3-compatible storage"
        case .sftp: return "SFTP server"
        case .webdav: return "WebDAV share"
        }
    }

    public var defaultPort: Int {
        switch self {
        case .s3: return 443
        case .sftp: return 22
        case .webdav: return 443
        }
    }
}

public enum SFTPAuthMethod: String, Codable, Sendable, CaseIterable {
    case password
    case privateKey
}

/// One saved connection. Secrets are never stored here; they live in the Keychain under `id`.
public struct ConnectionConfig: Codable, Identifiable, Hashable, Sendable {
    public var id: UUID
    /// The name shown in the Finder sidebar and the menu.
    public var name: String
    public var kind: RemoteKind

    /// S3: endpoint URL (`https://s3.eu-west-1.amazonaws.com`). WebDAV: share URL. SFTP: host name.
    public var address: String
    /// SFTP only; S3 and WebDAV take the port from the URL.
    public var port: Int?
    /// SFTP and WebDAV user name; S3 access key ID.
    public var username: String
    /// SFTP: folder on the server (`/home/me/files`); S3: key prefix inside the bucket; WebDAV: unused.
    public var remoteFolder: String

    // S3
    public var bucket: String
    public var region: String
    /// Path-style URLs (`endpoint/bucket/key`), needed by MinIO and most self-hosted servers.
    public var pathStyle: Bool

    // SFTP
    public var sftpAuth: SFTPAuthMethod
    /// The host key trusted on first connection (OpenSSH public key format).
    public var trustedHostKey: String?

    public var createdAt: Date

    public init(
        id: UUID = UUID(),
        name: String,
        kind: RemoteKind,
        address: String,
        port: Int? = nil,
        username: String = "",
        remoteFolder: String = "",
        bucket: String = "",
        region: String = "us-east-1",
        pathStyle: Bool = true,
        sftpAuth: SFTPAuthMethod = .password,
        trustedHostKey: String? = nil,
        createdAt: Date = Date()
    ) {
        self.id = id
        self.name = name
        self.kind = kind
        self.address = address
        self.port = port
        self.username = username
        self.remoteFolder = remoteFolder
        self.bucket = bucket
        self.region = region
        self.pathStyle = pathStyle
        self.sftpAuth = sftpAuth
        self.trustedHostKey = trustedHostKey
        self.createdAt = Date(timeIntervalSince1970: createdAt.timeIntervalSince1970.rounded(.down))
    }

    /// The URL for S3 and WebDAV connections.
    public var url: URL? {
        let trimmed = address.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let url = URL(string: trimmed), let scheme = url.scheme?.lowercased(),
              scheme == "https" || scheme == "http", url.host != nil else { return nil }
        return url
    }

    /// Plain HTTP is only allowed to this Mac (local test servers); everything else must use HTTPS.
    public var usesInsecureTransport: Bool {
        url?.scheme?.lowercased() == "http"
    }

    public var isLoopback: Bool {
        let host: String
        if kind == .sftp { host = address } else { host = url?.host ?? "" }
        return ["localhost", "127.0.0.1", "::1", "[::1]"].contains(host.lowercased())
    }

    /// Where it points, for the menu and the card ("files.example.com", "bucket on s3.amazonaws.com").
    public var locationSummary: String {
        switch kind {
        case .s3:
            let host = url?.host ?? address
            return bucket.isEmpty ? host : "\(bucket) on \(host)"
        case .sftp:
            let hostPart = (port ?? 22) == 22 ? address : "\(address):\(port ?? 22)"
            return username.isEmpty ? hostPart : "\(username)@\(hostPart)"
        case .webdav:
            guard let url else { return address }
            let path = url.path.isEmpty || url.path == "/" ? "" : url.path
            return (url.host ?? address) + path
        }
    }

    /// Problems with the form, in plain words. Empty when it can be saved.
    public func validationProblems(hasSecret: Bool) -> [String] {
        var problems: [String] = []
        if name.trimmingCharacters(in: .whitespaces).isEmpty { problems.append("Give the connection a name.") }
        if name.contains("/") || name.contains(":") { problems.append("The name can't contain / or :.") }
        switch kind {
        case .s3:
            if url == nil { problems.append("Enter the endpoint as a full URL, starting with https://.") }
            else if usesInsecureTransport && !isLoopback { problems.append("Use https:// for servers other than this Mac.") }
            if bucket.trimmingCharacters(in: .whitespaces).isEmpty { problems.append("Enter the bucket name.") }
            if username.isEmpty { problems.append("Enter the access key ID.") }
            if !hasSecret { problems.append("Enter the secret access key.") }
        case .sftp:
            if address.trimmingCharacters(in: .whitespaces).isEmpty || address.contains("/") { problems.append("Enter the server's host name.") }
            if let port, !(1...65535).contains(port) { problems.append("The port must be between 1 and 65535.") }
            if username.isEmpty { problems.append("Enter the user name.") }
            if !hasSecret { problems.append(sftpAuth == .password ? "Enter the password." : "Choose a private key.") }
        case .webdav:
            if url == nil { problems.append("Enter the share as a full URL, starting with https://.") }
            else if usesInsecureTransport && !isLoopback { problems.append("Use https:// for servers other than this Mac.") }
        }
        return problems
    }

    /// The remote folder as a list of components (`""` and `/` mean the top level).
    public var rootComponents: [String] {
        remoteFolder.split(separator: "/").map(String.init).filter { RemotePath.isValidName($0) }
    }
}

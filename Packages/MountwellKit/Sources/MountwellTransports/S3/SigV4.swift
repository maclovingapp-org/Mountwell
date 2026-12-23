import CryptoKit
import Foundation

/// AWS Signature Version 4 for S3 requests.
public struct SigV4Signer: Sendable {
    public var accessKey: String
    public var secretKey: String
    public var region: String
    public var service: String

    public init(accessKey: String, secretKey: String, region: String, service: String = "s3") {
        self.accessKey = accessKey
        self.secretKey = secretKey
        self.region = region.isEmpty ? "us-east-1" : region
        self.service = service
    }

    public static let unsignedPayload = "UNSIGNED-PAYLOAD"
    public static let emptyPayloadHash = "e3b0c44298fc1c149afbf4c8996fb92427ae41e4649b934ca495991b7852b855"

    /// The canonical request, string to sign and signature, exposed for tests.
    public struct Signature: Sendable {
        public var canonicalRequest: String
        public var stringToSign: String
        public var signature: String
        public var authorization: String
        public var amzDate: String
    }

    /// Signs a request.
    /// - Parameters:
    ///   - encodedPath: the URI path exactly as sent, already percent-encoded.
    ///   - query: decoded query items; they're encoded and sorted here.
    ///   - headers: headers to sign (besides host, x-amz-date and x-amz-content-sha256, which are added).
    public func sign(method: String, host: String, encodedPath: String, query: [(String, String)], headers: [String: String],
                     payloadHash: String, date: Date) -> (headers: [String: String], signature: Signature) {
        let amzDate = Self.amzDateFormatter.string(from: date)
        let shortDate = String(amzDate.prefix(8))

        var allHeaders: [String: String] = [:]
        for (k, v) in headers { allHeaders[k.lowercased()] = v }
        allHeaders["host"] = host
        allHeaders["x-amz-date"] = amzDate
        allHeaders["x-amz-content-sha256"] = payloadHash

        let sortedHeaderNames = allHeaders.keys.sorted()
        let canonicalHeaders = sortedHeaderNames
            .map { "\($0):\(Self.trimHeaderValue(allHeaders[$0] ?? ""))\n" }
            .joined()
        let signedHeaders = sortedHeaderNames.joined(separator: ";")

        var encodedQuery: [(String, String)] = query.map { pair in
            (Self.encode(pair.0, keepSlash: false), Self.encode(pair.1, keepSlash: false))
        }
        encodedQuery.sort { (a: (String, String), b: (String, String)) -> Bool in
            a.0 == b.0 ? a.1 < b.1 : a.0 < b.0
        }
        let canonicalQuery: String = encodedQuery.map { "\($0.0)=\($0.1)" }.joined(separator: "&")

        let canonicalRequest = [
            method, encodedPath.isEmpty ? "/" : encodedPath, canonicalQuery, canonicalHeaders, signedHeaders, payloadHash,
        ].joined(separator: "\n")

        let scope = "\(shortDate)/\(region)/\(service)/aws4_request"
        let stringToSign = [
            "AWS4-HMAC-SHA256", amzDate, scope, Self.hex(SHA256.hash(data: Data(canonicalRequest.utf8))),
        ].joined(separator: "\n")

        var key = SymmetricKey(data: Data("AWS4\(secretKey)".utf8))
        for part in [shortDate, region, service, "aws4_request"] {
            key = SymmetricKey(data: Data(HMAC<SHA256>.authenticationCode(for: Data(part.utf8), using: key)))
        }
        let signature = Self.hex(HMAC<SHA256>.authenticationCode(for: Data(stringToSign.utf8), using: key))
        let authorization = "AWS4-HMAC-SHA256 Credential=\(accessKey)/\(scope), SignedHeaders=\(signedHeaders), Signature=\(signature)"

        var out = allHeaders
        out.removeValue(forKey: "host")
        out["Authorization"] = authorization
        return (out, Signature(canonicalRequest: canonicalRequest, stringToSign: stringToSign, signature: signature,
                               authorization: authorization, amzDate: amzDate))
    }

    private static let amzDateFormatter: DateFormatter = {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.timeZone = TimeZone(identifier: "UTC")
        f.dateFormat = "yyyyMMdd'T'HHmmss'Z'"
        return f
    }()

    private static func trimHeaderValue(_ value: String) -> String {
        value.trimmingCharacters(in: .whitespaces)
            .split(separator: " ", omittingEmptySubsequences: true).joined(separator: " ")
    }

    /// RFC 3986 encoding as S3 expects: unreserved characters stay, everything else is %XX (uppercase).
    public static func encode(_ string: String, keepSlash: Bool) -> String {
        var out = ""
        for byte in string.utf8 {
            switch byte {
            case UInt8(ascii: "A")...UInt8(ascii: "Z"), UInt8(ascii: "a")...UInt8(ascii: "z"),
                 UInt8(ascii: "0")...UInt8(ascii: "9"), UInt8(ascii: "-"), UInt8(ascii: "_"), UInt8(ascii: "."), UInt8(ascii: "~"):
                out.append(Character(UnicodeScalar(byte)))
            case UInt8(ascii: "/") where keepSlash:
                out.append("/")
            default:
                out += String(format: "%%%02X", byte)
            }
        }
        return out
    }

    public static func hex<D: Sequence>(_ digest: D) -> String where D.Element == UInt8 {
        digest.map { String(format: "%02x", $0) }.joined()
    }
}

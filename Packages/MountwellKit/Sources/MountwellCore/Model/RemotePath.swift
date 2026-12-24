import Foundation

/// A path inside a connection, relative to the connection's root folder. The root is `/`.
///
/// Components never contain `/`, are never empty and are never `.` or `..`, so a path can't climb
/// out of the connection's root.
public struct RemotePath: Hashable, Sendable, Codable, Comparable, CustomStringConvertible {
    public let components: [String]

    public static let root = RemotePath(components: [])

    public init(components: [String]) {
        self.components = components
    }

    /// Parses `/a/b/c` (leading and trailing slashes optional). Unsafe components are rejected.
    public init?(_ string: String) {
        var parts: [String] = []
        // Split on the byte, not the character: "/" followed by a combining accent is a different character.
        for raw in string.utf8.split(separator: UInt8(ascii: "/"), omittingEmptySubsequences: true) {
            let part = String(Substring(raw))
            guard RemotePath.isValidName(part) else { return nil }
            parts.append(part)
        }
        self.components = parts
    }

    public static func isValidName(_ name: String) -> Bool {
        !name.isEmpty && name != "." && name != ".." && !name.utf8.contains { $0 == UInt8(ascii: "/") || $0 == 0 }
    }

    public var isRoot: Bool { components.isEmpty }
    public var name: String { components.last ?? "" }
    public var parent: RemotePath { isRoot ? self : RemotePath(components: Array(components.dropLast())) }

    public func appending(_ name: String) -> RemotePath {
        RemotePath(components: components + [name])
    }

    /// `true` when `self` is `other` or lies inside it.
    public func isDescendant(of other: RemotePath) -> Bool {
        components.count >= other.components.count && Array(components.prefix(other.components.count)) == other.components
    }

    /// Replaces the `old` prefix with `new` (used when a folder moves).
    public func rebased(from old: RemotePath, to new: RemotePath) -> RemotePath {
        guard isDescendant(of: old) else { return self }
        return RemotePath(components: new.components + components.dropFirst(old.components.count))
    }

    /// `/a/b/c`, `/` for the root.
    public var string: String { "/" + components.joined(separator: "/") }
    public var description: String { string }

    public static func < (lhs: RemotePath, rhs: RemotePath) -> Bool { lhs.string < rhs.string }

    public init(from decoder: Decoder) throws {
        let container = try decoder.singleValueContainer()
        let value = try container.decode(String.self)
        guard let path = RemotePath(value) else {
            throw DecodingError.dataCorruptedError(in: container, debugDescription: "Invalid remote path")
        }
        self = path
    }

    public func encode(to encoder: Encoder) throws {
        var container = encoder.singleValueContainer()
        try container.encode(string)
    }
}

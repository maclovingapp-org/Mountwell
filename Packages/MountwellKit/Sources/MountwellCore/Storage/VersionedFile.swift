import Foundation

public enum VersionedFileError: Error, Equatable, Sendable {
    /// Written by a newer Mountwell. It's left untouched.
    case newerFormat(Int)
    /// Couldn't be read; it was moved aside to the given file name.
    case damaged(setAsideName: String)
}

/// A small JSON document with a format version, written atomically.
///
/// - A file from a newer format is refused and never modified.
/// - A damaged file is moved aside (`name.damaged-<date>.json`) and reported, never silently discarded.
public struct VersionedFile<Payload: Codable & Sendable>: Sendable {
    public let url: URL
    public let currentVersion: Int

    public init(url: URL, currentVersion: Int) {
        self.url = url
        self.currentVersion = currentVersion
    }

    private struct Envelope: Codable {
        var formatVersion: Int
        var payload: Payload
    }

    private struct VersionProbe: Decodable {
        var formatVersion: Int
    }

    /// Returns nil when there is no file yet.
    public func read() throws -> Payload? {
        guard FileManager.default.fileExists(atPath: url.path) else { return nil }
        let data: Data
        do {
            data = try Data(contentsOf: url)
        } catch {
            throw VersionedFileError.damaged(setAsideName: try setAside())
        }
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        if let probe = try? decoder.decode(VersionProbe.self, from: data), probe.formatVersion > currentVersion {
            throw VersionedFileError.newerFormat(probe.formatVersion)
        }
        do {
            return try decoder.decode(Envelope.self, from: data).payload
        } catch {
            throw VersionedFileError.damaged(setAsideName: try setAside())
        }
    }

    public func write(_ payload: Payload) throws {
        // Refuse to overwrite a file from a newer format.
        if let data = try? Data(contentsOf: url),
           let probe = try? JSONDecoder().decode(VersionProbe.self, from: data),
           probe.formatVersion > currentVersion {
            throw VersionedFileError.newerFormat(probe.formatVersion)
        }
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        let data = try encoder.encode(Envelope(formatVersion: currentVersion, payload: payload))
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try data.write(to: url, options: .atomic)
    }

    private func setAside() throws -> String {
        let stamp = ISO8601DateFormatter().string(from: Date()).replacingOccurrences(of: ":", with: "-")
        let base = url.deletingPathExtension().lastPathComponent
        let name = "\(base).damaged-\(stamp).\(url.pathExtension)"
        let target = url.deletingLastPathComponent().appendingPathComponent(name)
        try? FileManager.default.removeItem(at: target)
        try FileManager.default.moveItem(at: url, to: target)
        return name
    }
}

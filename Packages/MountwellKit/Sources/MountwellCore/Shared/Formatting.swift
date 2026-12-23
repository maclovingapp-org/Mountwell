import Foundation
import os

public enum ByteFormat {
    /// "1.2 GB", "340 MB", "12 KB", "0 KB" — decimal units, like Finder.
    public static func string(_ bytes: Int64) -> String {
        let formatter = ByteCountFormatter()
        formatter.countStyle = .file
        formatter.allowedUnits = [.useKB, .useMB, .useGB, .useTB]
        formatter.includesActualByteCount = false
        formatter.zeroPadsFractionDigits = false
        return formatter.string(fromByteCount: max(0, bytes))
    }

    /// The number and the unit apart, for the elevation readout ("1.2", "GB").
    public static func parts(_ bytes: Int64) -> (value: String, unit: String) {
        let full = string(bytes)
        let pieces = full.split(separator: " ", maxSplits: 1).map(String.init)
        guard pieces.count == 2 else { return (full, "") }
        return (pieces[0], pieces[1])
    }
}

/// Logging. File names and paths are private (redacted in system logs unless a profile reveals them);
/// file contents and document text are never logged.
public enum Log {
    public static let subsystem = MountwellIdentity.bundleID
    public static let app = Logger(subsystem: subsystem, category: "app")
    public static let sync = Logger(subsystem: subsystem, category: "sync")
    public static let transport = Logger(subsystem: subsystem, category: "transport")
    public static let cache = Logger(subsystem: subsystem, category: "cache")
}

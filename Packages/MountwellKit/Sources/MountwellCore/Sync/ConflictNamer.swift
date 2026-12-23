import Foundation

/// Names the copy kept when the same file changed on this Mac and on the server.
///
/// `Report.docx` becomes `Report (conflict from Studio Mac, 2026-11-13 22.10).docx`. The name says what
/// happened, where the copy came from and when, sorts next to the original, and never replaces anything.
public enum ConflictNamer {
    public static func conflictName(for name: String, device: String, date: Date, timeZone: TimeZone = .current, taken: Set<String>) -> String {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = timeZone
        formatter.dateFormat = "yyyy-MM-dd HH.mm"
        let stamp = formatter.string(from: date)
        let cleanDevice = device
            .replacingOccurrences(of: "/", with: "-")
            .replacingOccurrences(of: ":", with: "-")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        let (base, ext) = split(name)
        let label = cleanDevice.isEmpty ? "conflict, \(stamp)" : "conflict from \(cleanDevice), \(stamp)"
        var candidate = compose(base: base, suffix: " (\(label))", ext: ext)
        var counter = 2
        let lowered = Set(taken.map { $0.lowercased() })
        while lowered.contains(candidate.lowercased()) {
            candidate = compose(base: base, suffix: " (\(label) \(counter))", ext: ext)
            counter += 1
        }
        return candidate
    }

    /// Splits `name.tar.gz` style names conservatively: only the last extension, and never for dot files.
    static func split(_ name: String) -> (String, String?) {
        guard let dot = name.lastIndex(of: "."), dot != name.startIndex else { return (name, nil) }
        let ext = String(name[name.index(after: dot)...])
        guard !ext.isEmpty, ext.count <= 12, !ext.contains(" ") else { return (name, nil) }
        return (String(name[..<dot]), ext)
    }

    private static func compose(base: String, suffix: String, ext: String?) -> String {
        // Keep names within the 255-byte limit most servers have.
        var trimmedBase = base
        let extPart = ext.map { "." + $0 } ?? ""
        while (trimmedBase + suffix + extPart).utf8.count > 255, !trimmedBase.isEmpty {
            trimmedBase.removeLast()
        }
        return trimmedBase + suffix + extPart
    }
}

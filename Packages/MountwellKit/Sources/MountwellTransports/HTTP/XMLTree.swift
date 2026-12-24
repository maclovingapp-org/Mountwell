import Foundation

/// A tiny XML tree, enough for S3 and WebDAV responses. Namespace prefixes are dropped from names
/// (`d:href` becomes `href`); namespace URIs are kept for callers that care.
final class XMLElementNode {
    let name: String
    let namespace: String?
    var text = ""
    var children: [XMLElementNode] = []

    init(name: String, namespace: String?) {
        self.name = name
        self.namespace = namespace
    }

    func child(_ name: String) -> XMLElementNode? { children.first { $0.name == name } }
    func all(_ name: String) -> [XMLElementNode] { children.filter { $0.name == name } }
    func value(_ name: String) -> String? { child(name)?.text.trimmingCharacters(in: .whitespacesAndNewlines) }

    /// Depth-first search.
    func descendants(_ name: String) -> [XMLElementNode] {
        var found: [XMLElementNode] = []
        for c in children {
            if c.name == name { found.append(c) }
            found += c.descendants(name)
        }
        return found
    }

    static func parse(_ data: Data) -> XMLElementNode? {
        let delegate = Builder()
        let parser = XMLParser(data: data)
        parser.shouldProcessNamespaces = true
        parser.shouldResolveExternalEntities = false
        parser.delegate = delegate
        guard parser.parse() else { return nil }
        return delegate.root
    }

    private final class Builder: NSObject, XMLParserDelegate {
        var root: XMLElementNode?
        var stack: [XMLElementNode] = []
        static let maximumDepth = 64

        func parser(_ parser: XMLParser, didStartElement elementName: String, namespaceURI: String?, qualifiedName qName: String?, attributes attributeDict: [String: String] = [:]) {
            let local = elementName.split(separator: ":").last.map(String.init) ?? elementName
            let node = XMLElementNode(name: local, namespace: namespaceURI)
            if let parent = stack.last { parent.children.append(node) } else { root = node }
            stack.append(node)
            // Real answers are a handful of levels deep. Freeing a tree this code let grow without limit overflows the stack.
            if stack.count > Self.maximumDepth { parser.abortParsing() }
        }

        func parser(_ parser: XMLParser, foundCharacters string: String) {
            stack.last?.text += string
        }

        func parser(_ parser: XMLParser, foundCDATA CDATABlock: Data) {
            stack.last?.text += String(decoding: CDATABlock, as: UTF8.self)
        }

        func parser(_ parser: XMLParser, didEndElement elementName: String, namespaceURI: String?, qualifiedName qName: String?) {
            _ = stack.popLast()
        }
    }
}

enum HTTPDate {
    private static let rfc1123: DateFormatter = {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.timeZone = TimeZone(identifier: "GMT")
        f.dateFormat = "EEE, dd MMM yyyy HH:mm:ss zzz"
        return f
    }()

    static func parse(_ string: String?) -> Date? {
        guard let string = string?.trimmingCharacters(in: .whitespacesAndNewlines), !string.isEmpty else { return nil }
        return rfc1123.date(from: string)
            ?? (try? Date(string, strategy: Date.ISO8601FormatStyle(includingFractionalSeconds: true)))
            ?? (try? Date(string, strategy: Date.ISO8601FormatStyle()))
    }

    static func format(_ date: Date) -> String { rfc1123.string(from: date) }
}

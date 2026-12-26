import Foundation
#if canImport(FoundationXML)
import FoundationXML
#endif

/// Reads the four things we need from each `<item>` in the podcast's RSS feed: GUID, title,
/// image and date.
///
/// Everything else is skipped without being looked at, so a mistake in another field can't
/// make us lose the feed. An unreadable date only leaves that episode without a date.
final class PodcastFeedParser: NSObject, XMLParserDelegate {

    struct Item {
        var guid: String?
        var title: String?
        var imageURL: String?
        var pubDate: Date?
    }

    struct ParsingError: Error, CustomStringConvertible {
        let description: String
    }

    private static let itemPath = ["rss", "channel", "item"]

    private var items: [Item] = []
    /// The open elements, from the root to the current one.
    private var path: [String] = []
    private var text = ""
    private var finishedRoot = false

    /// The feed's items in the order they appear. Empty when the XML isn't an RSS feed.
    static func items(in data: Data) throws(ParsingError) -> [Item] {
        let reader = PodcastFeedParser()
        let parser = XMLParser(data: data)
        parser.delegate = reader

        // The closing tag decides, not parse()'s result. On Linux, parse() returns true for a
        // feed that was cut off, and junk after the closing tag makes it return false even
        // though we have the whole feed.
        _ = parser.parse()
        guard reader.finishedRoot else {
            let reason = parser.parserError.map { "\($0)" } ?? "the feed ends before its closing tag"
            throw ParsingError(description: "line \(parser.lineNumber): \(reason)")
        }
        return reader.items
    }

    // MARK: - XMLParserDelegate

    func parser(
        _ parser: XMLParser,
        didStartElement elementName: String,
        namespaceURI: String?,
        qualifiedName qName: String?,
        attributes attributeDict: [String: String] = [:]
    ) {
        if path == Self.itemPath, elementName == "itunes:image" {
            items[items.count - 1].imageURL = attributeDict["href"]
        }
        path.append(elementName)
        text = ""
        if path == Self.itemPath {
            items.append(Item())
        }
    }

    func parser(_ parser: XMLParser, foundCharacters string: String) {
        text += string
    }

    func parser(_ parser: XMLParser, foundCDATA CDATABlock: Data) {
        text += String(decoding: CDATABlock, as: UTF8.self)
    }

    func parser(
        _ parser: XMLParser,
        didEndElement elementName: String,
        namespaceURI: String?,
        qualifiedName qName: String?
    ) {
        // On Linux the parser carries on after an error, so don't count on tags being balanced.
        guard path.popLast() != nil else { return }
        if path.isEmpty { finishedRoot = true }

        let value = text.trimmingCharacters(in: .whitespacesAndNewlines)
        text = ""
        guard path == Self.itemPath, !value.isEmpty else { return }

        switch elementName {
        case "guid": items[items.count - 1].guid = value
        case "title": items[items.count - 1].title = value
        case "pubDate": items[items.count - 1].pubDate = Self.date(from: value)
        default: break
        }
    }

    // MARK: - Dates

    /// RSS dates ("Wed, 16 Dec 2026 16:06:47 +0000"), which is what Spreaker sends, then
    /// ISO 8601 ("2026-12-16T16:06:47Z") in case that ever changes.
    private static let dateFormatters: [DateFormatter] = [
        "EEE, d MMM yyyy HH:mm:ss zzz",
        "yyyy-MM-dd'T'HH:mm:ssZZZZZ",
    ].map { format in
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = TimeZone(secondsFromGMT: 0)
        formatter.dateFormat = format
        return formatter
    }

    private static func date(from text: String) -> Date? {
        dateFormatters.lazy.compactMap { $0.date(from: text) }.first
    }
}

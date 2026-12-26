@testable import App
import Testing
import VaporTesting
import Foundation

struct RSSPollingServiceTests {

    @Test func `Spreaker style URL returns last path component`() {
        let guid = "https://api.spreaker.com/episode/69980761"
        #expect(RSSPollingService.parseEpisodeId(from: guid) == "69980761")
    }

    @Test func `WordPress style query returns p value`() {
        let guid = "https://example.com/?p=40097"
        #expect(RSSPollingService.parseEpisodeId(from: guid) == "40097")
    }

    @Test func `WordPress style query among other params`() {
        let guid = "https://example.com/?utm_source=rss&p=12345"
        #expect(RSSPollingService.parseEpisodeId(from: guid) == "12345")
    }

    @Test func `Plain GUID is used as is`() {
        let guid = "not-a-url-just-a-guid"
        #expect(RSSPollingService.parseEpisodeId(from: guid) == guid)
    }

    @Test func `URL with no usable path or query falls back to full GUID`() {
        let guid = "https://example.com/"
        #expect(RSSPollingService.parseEpisodeId(from: guid) == guid)
    }

    // MARK: - Feed parsing

    @Test func `Parse feed returns latest episode and all items`() throws {
        let snapshot = try RSSPollingService.parseFeed(Self.feed(itemCount: 6))

        #expect(snapshot.latest.guid == "https://api.spreaker.com/episode/1006")
        #expect(snapshot.latest.title == "II - 2026.6 - Episódio 6")
        #expect(snapshot.latest.imageURL == "https://images.example.com/1006.jpg")
        #expect(snapshot.episodes.map(\.guid).last == "https://api.spreaker.com/episode/1001")
        #expect(snapshot.episodes.count == 6)
    }

    @Test func `Parse feed rejects feed with too few items`() {
        let error = #expect(throws: RSSPollingService.FeedError.self) {
            try RSSPollingService.parseFeed(Self.feed(itemCount: 2))
        }
        guard case .tooFewItems(2) = error else {
            Issue.record("Expected tooFewItems(2), got \(String(describing: error))")
            return
        }
    }

    @Test func `Parse feed rejects latest item without GUID`() {
        let data = Self.feed(itemCount: 5, latestHasGUID: false)
        let error = #expect(throws: RSSPollingService.FeedError.self) {
            try RSSPollingService.parseFeed(data)
        }
        guard case .missingLatestGUID = error else {
            Issue.record("Expected missingLatestGUID, got \(String(describing: error))")
            return
        }
    }

    @Test func `Parse feed rejects invalid XML`() {
        let error = #expect(throws: RSSPollingService.FeedError.self) {
            try RSSPollingService.parseFeed(Data("<html>Bad Gateway".utf8))
        }
        guard case .parse = error else {
            Issue.record("Expected parse, got \(String(describing: error))")
            return
        }
    }

    @Test func `Parse feed rejects a page that isn't a feed`() {
        #expect(throws: RSSPollingService.FeedError.self) {
            try RSSPollingService.parseFeed(Data("<html><body>Bad Gateway</body></html>".utf8))
        }
    }

    @Test func `Parse feed rejects a feed cut off halfway`() {
        let data = Self.feed(itemCount: 10)
        let error = #expect(throws: RSSPollingService.FeedError.self) {
            try RSSPollingService.parseFeed(data.prefix(data.count - 100))
        }
        guard case .parse = error else {
            Issue.record("Expected parse, got \(String(describing: error))")
            return
        }
    }

    @Test func `Parse feed ignores junk after the end`() throws {
        let snapshot = try RSSPollingService.parseFeed(Self.feed(itemCount: 6) + Data("\n[]".utf8))
        #expect(snapshot.episodes.count == 6)
    }

    // All of these are 2026-10-26 22:02:54 UTC.
    @Test(arguments: [
        "Mon, 26 Oct 2026 22:02:54 +0000",
        "Mon, 26 Oct 2026 19:02:54 -0300",
        "Mon, 26 Oct 2026 22:02:54 GMT",
        "2026-10-26T22:02:54Z",
        "2026-10-26T19:02:54-03:00",
    ])
    func `Parse feed reads the date`(text: String) throws {
        let snapshot = try RSSPollingService.parseFeed(Self.feed(itemCount: 6, latestDate: text))
        #expect(snapshot.latest.pubDate == Date(timeIntervalSince1970: 1_793_052_174))
    }

    @Test(arguments: ["", "not a date", "Mon, 32 Oct 2026 22:02:54 +0000"])
    func `An unreadable date doesn't lose the episode or the feed`(text: String) throws {
        let snapshot = try RSSPollingService.parseFeed(Self.feed(itemCount: 6, latestDate: text))
        #expect(snapshot.latest.guid == "https://api.spreaker.com/episode/1006")
        #expect(snapshot.latest.pubDate == nil)
        #expect(snapshot.episodes.count == 6)
        #expect(snapshot.episodes.dropFirst().allSatisfy { $0.pubDate != nil })
    }

    @Test(arguments: [
        "<itunes:season>II</itunes:season>",
        "<itunes:order>x</itunes:order>",
        #"<enclosure url="https://example.com/a.mp3" length="" type="audio/mpeg"/>"#,
        "<enclosure/>",
    ])
    func `A malformed field we don't use is ignored`(xml: String) throws {
        let snapshot = try RSSPollingService.parseFeed(Self.feed(itemCount: 6, latestExtra: xml))
        let plain = try RSSPollingService.parseFeed(Self.feed(itemCount: 6))
        #expect(snapshot.episodes == plain.episodes)
    }

    @Test func `Titles keep accents, entities and CDATA text`() throws {
        let escaped = try RSSPollingService.parseFeed(Self.feed(itemCount: 6, latestTitle: "Delírio &amp; &quot;Cia&quot; &#233;"))
        #expect(escaped.latest.title == #"Delírio & "Cia" é"#)

        let cdata = try RSSPollingService.parseFeed(Self.feed(itemCount: 6, latestTitle: "<![CDATA[Medo & <Delírio>]]>"))
        #expect(cdata.latest.title == "Medo & <Delírio>")
    }

    @Test func `Only the episode's own fields count`() throws {
        // The channel has a title and image too, and other elements can nest a title.
        let nested = "<media:content><title>Outro</title><guid>outro</guid></media:content>"
        let snapshot = try RSSPollingService.parseFeed(Self.feed(itemCount: 6, latestExtra: nested))
        #expect(snapshot.latest.title == "II - 2026.6 - Episódio 6")
        #expect(snapshot.latest.guid == "https://api.spreaker.com/episode/1006")
    }

    @Test func `An older episode without a GUID is left out`() throws {
        let text = String(decoding: Self.feed(itemCount: 6), as: UTF8.self)
            .replacingOccurrences(of: #"<guid isPermaLink="false">https://api.spreaker.com/episode/1003</guid>"#, with: "")
        let snapshot = try RSSPollingService.parseFeed(Data(text.utf8))
        #expect(snapshot.episodes.map { RSSPollingService.parseEpisodeId(from: $0.guid) } == ["1006", "1005", "1004", "1002", "1001"])
    }

    /// A feed shaped like Spreaker's, newest episode first. The `latest…` values change only
    /// the first item.
    private static func feed(
        itemCount: Int,
        latestHasGUID: Bool = true,
        latestTitle: String? = nil,
        latestDate: String? = nil,
        latestExtra: String = ""
    ) -> Data {
        let items = (1...itemCount).reversed().map { number in
            let id = 1000 + number
            let isLatest = number == itemCount
            let guid = isLatest && !latestHasGUID
                ? ""
                : #"<guid isPermaLink="false">https://api.spreaker.com/episode/\#(id)</guid>"#
            let title = (isLatest ? latestTitle : nil) ?? "II - 2026.\(number) - Episódio \(number)"
            let date = (isLatest ? latestDate : nil) ?? "Fri, \(10 + number) Oct 2026 22:02:54 +0000"
            return """
            <item><title>\(title)</title>\(guid)\
            <pubDate>\(date)</pubDate>\
            <itunes:image href="https://images.example.com/\(id).jpg"/>\(isLatest ? latestExtra : "")</item>
            """
        }
        return Data("""
        <?xml version="1.0" encoding="UTF-8"?>
        <rss xmlns:itunes="http://www.itunes.com/dtds/podcast-1.0.dtd" xmlns:media="http://search.yahoo.com/mrss/" version="2.0"><channel>
        <title>Medo e Delírio em Brasília</title>
        <itunes:image href="https://images.example.com/show.jpg"/>
        \(items.joined(separator: "\n"))
        </channel></rss>
        """.utf8)
    }
}

import Foundation
import Testing
@testable import QBTSwift

struct RSSParserTests {
    @Test func rssParserKeepsGuidAuthorSummaryAndTorrentEnclosure() throws {
        let payload = Data(
            """
            <rss version="2.0" xmlns:dc="http://purl.org/dc/elements/1.1/">
                <channel>
                    <title>Linux ISOs</title>
                    <item>
                        <guid>ubuntu-2604</guid>
                        <title>Ubuntu 26.04</title>
                        <dc:creator>Release Team</dc:creator>
                        <link>https://example.invalid/releases/ubuntu</link>
                        <enclosure url="https://example.invalid/releases/ubuntu.torrent" type="application/x-bittorrent" />
                        <pubDate>Thu, 30 Apr 2026 10:00:00 +0000</pubDate>
                        <description>Desktop image</description>
                    </item>
                    <item>
                        <guid>ubuntu-2604</guid>
                        <title>Duplicate</title>
                        <link>https://example.invalid/duplicate</link>
                    </item>
                </channel>
            </rss>
            """.utf8
        )

        let feed = try RSSFeedParser().parse(payload)
        let article = try #require(feed.articles.first)

        #expect(feed.title == "Linux ISOs")
        #expect(feed.articles.count == 1)
        #expect(article.id == "ubuntu-2604")
        #expect(article.author == "Release Team")
        #expect(article.link == URL(string: "https://example.invalid/releases/ubuntu"))
        #expect(article.torrentURL == URL(string: "https://example.invalid/releases/ubuntu.torrent"))
        #expect(article.torrentSource == article.torrentURL)
        #expect(article.summary == "Desktop image")
        #expect(article.publishedAt != nil)
    }

    @Test func rssParserAcceptsMimeTypedTorrentEnclosureWithoutTorrentExtensionAndNestedSummary() throws {
        let payload = Data(
            """
            <rss version="2.0">
                <channel>
                    <title>Signed Links</title>
                    <item>
                        <title>Signed Torrent</title>
                        <link>https://example.invalid/news</link>
                        <enclosure url="https://example.invalid/download?id=123" type="application/x-bittorrent" />
                        <description>hello <b>world</b>&nbsp;again</description>
                    </item>
                </channel>
            </rss>
            """.utf8
        )

        let feed = try RSSFeedParser().parse(payload)
        let article = try #require(feed.articles.first)

        #expect(feed.title == "Signed Links")
        #expect(article.torrentURL == URL(string: "https://example.invalid/download?id=123"))
        #expect(article.summary == "hello world\u{00A0}again")
    }

    @Test func rssParserKeepsCDataSummary() throws {
        let payload = Data(
            """
            <rss version="2.0">
                <channel>
                    <title>CDATA</title>
                    <item>
                        <title>Magnet</title>
                        <link>magnet:?xt=urn:btih:0123456789abcdef0123456789abcdef01234567</link>
                        <description><![CDATA[hello <b>world</b>]]></description>
                    </item>
                </channel>
            </rss>
            """.utf8
        )

        let feed = try RSSFeedParser().parse(payload)
        let article = try #require(feed.articles.first)

        #expect(article.summary == "hello <b>world</b>")
    }

    @Test func atomParserKeepsAlternateAndEnclosureLinks() throws {
        let payload = Data(
            """
            <feed xmlns="http://www.w3.org/2005/Atom">
                <title>Atom Releases</title>
                <entry>
                    <id>tag:example.invalid,2026:arch</id>
                    <title>Arch Snapshot</title>
                    <author><name>Arch Team</name></author>
                    <link rel="alternate" href="https://example.invalid/news/arch" />
                    <link rel="enclosure" type="application/x-bittorrent" href="https://example.invalid/files/arch.torrent" />
                    <updated>2026-04-30T10:00:00Z</updated>
                    <summary>Rolling snapshot</summary>
                </entry>
            </feed>
            """.utf8
        )

        let feed = try RSSFeedParser().parse(payload)
        let article = try #require(feed.articles.first)

        #expect(feed.title == "Atom Releases")
        #expect(article.id == "tag:example.invalid,2026:arch")
        #expect(article.title == "Arch Snapshot")
        #expect(article.author == "Arch Team")
        #expect(article.link == URL(string: "https://example.invalid/news/arch"))
        #expect(article.torrentURL == URL(string: "https://example.invalid/files/arch.torrent"))
        #expect(article.summary == "Rolling snapshot")
        #expect(article.publishedAt != nil)
    }
}

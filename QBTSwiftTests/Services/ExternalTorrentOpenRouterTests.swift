import Foundation
import Testing
@testable import QBTSwift

struct ExternalTorrentOpenRouterTests {
    private let router = ExternalTorrentOpenRouter()

    @Test func acceptsMagnetURLsCaseInsensitively() throws {
        let lowercaseURL = try #require(URL(string: "magnet:?xt=urn:btih:abc123"))
        let uppercaseURL = try #require(URL(string: "MAGNET:?xt=urn:btih:def456"))

        #expect(router.route(for: lowercaseURL) == .magnet(lowercaseURL))
        #expect(router.route(for: uppercaseURL) == .magnet(uppercaseURL))
        #expect(router.canOpen(lowercaseURL))
        #expect(router.canOpen(uppercaseURL))
    }

    @Test func acceptsTorrentFileURLsCaseInsensitively() {
        let lowercaseURL = URL(fileURLWithPath: "/tmp/ubuntu.torrent")
        let uppercaseURL = URL(fileURLWithPath: "/tmp/Fedora.TORRENT")

        #expect(router.route(for: lowercaseURL) == .torrentFile(lowercaseURL))
        #expect(router.route(for: uppercaseURL) == .torrentFile(uppercaseURL))
        #expect(router.canOpen(lowercaseURL))
        #expect(router.canOpen(uppercaseURL))
    }

    @Test func rejectsUnrelatedURLs() throws {
        let webTorrentURL = try #require(URL(string: "https://example.com/ubuntu.torrent"))
        let webURL = try #require(URL(string: "https://example.com/download"))
        let textFileURL = URL(fileURLWithPath: "/tmp/ubuntu.txt")

        #expect(router.route(for: webTorrentURL) == nil)
        #expect(router.route(for: webURL) == nil)
        #expect(router.route(for: textFileURL) == nil)
        #expect(router.canOpen(webTorrentURL) == false)
        #expect(router.canOpen(webURL) == false)
        #expect(router.canOpen(textFileURL) == false)
    }
}

import AppKit
import Foundation
import Testing
@testable import QBTSwift

@MainActor
struct MacOSApplicationDelegateTests {
    @Test func queuesExternalURLsUntilHandlerIsInstalled() throws {
        let delegate = MacOSApplicationDelegate()
        let magnetURL = try #require(URL(string: "magnet:?xt=urn:btih:abc123"))

        delegate.application(NSApplication.shared, open: [magnetURL])

        #expect(delegate.pendingExternalOpenURLCount == 1)

        var deliveredURLs: [URL] = []
        delegate.installExternalOpenHandler { url in
            deliveredURLs.append(url)
        }

        #expect(deliveredURLs == [magnetURL])
        #expect(delegate.pendingExternalOpenURLCount == 0)
    }

    @Test func deliversExternalURLsImmediatelyWhenHandlerIsInstalled() throws {
        let delegate = MacOSApplicationDelegate()
        let firstURL = try #require(URL(string: "magnet:?xt=urn:btih:first"))
        let secondURL = try #require(URL(string: "magnet:?xt=urn:btih:second"))
        var deliveredURLs: [URL] = []

        delegate.installExternalOpenHandler { url in
            deliveredURLs.append(url)
        }
        delegate.application(NSApplication.shared, open: [firstURL, secondURL])

        #expect(deliveredURLs == [firstURL, secondURL])
        #expect(delegate.pendingExternalOpenURLCount == 0)
    }

    @Test func openFileQueuesTorrentFileURL() {
        let delegate = MacOSApplicationDelegate()
        let path = "/tmp/example.torrent"

        #expect(delegate.application(NSApplication.shared, openFile: path))
        #expect(delegate.pendingExternalOpenURLCount == 1)

        var deliveredURLs: [URL] = []
        delegate.installExternalOpenHandler { url in
            deliveredURLs.append(url)
        }

        #expect(deliveredURLs == [URL(fileURLWithPath: path)])
    }
}

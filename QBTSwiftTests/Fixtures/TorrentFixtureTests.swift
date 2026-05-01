import Testing
@testable import QBTSwift

struct TorrentFixtureTests {
    @Test func previewFixturesHaveStableIdentifiers() {
        let ids = TorrentSnapshot.previewTorrents.map(\.id.rawValue)

        #expect(ids == ["ubuntu-2404", "archlinux-current"])
    }
}

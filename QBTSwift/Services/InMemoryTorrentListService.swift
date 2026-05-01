import Foundation

@MainActor
struct InMemoryTorrentListService: TorrentListServicing {
    private let snapshots: [TorrentSnapshot]

    init(snapshots: [TorrentSnapshot]) {
        self.snapshots = snapshots
    }

    var torrents: [TorrentSnapshot] {
        snapshots
    }

    var summary: SessionSummary {
        SessionSummary(torrents: snapshots)
    }
}

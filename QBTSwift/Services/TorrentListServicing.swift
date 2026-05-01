import Foundation

@MainActor
protocol TorrentListServicing {
    var torrents: [TorrentSnapshot] { get }
    var summary: SessionSummary { get }
}

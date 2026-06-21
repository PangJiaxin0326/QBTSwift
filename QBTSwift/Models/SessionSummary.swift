import Foundation

struct SessionSummary: Equatable, Sendable {
    var torrentCount: Int
    var activeCount: Int
    var downloadRateBytesPerSecond: Int64
    var uploadRateBytesPerSecond: Int64

    static let empty = SessionSummary(
        torrentCount: 0,
        activeCount: 0,
        downloadRateBytesPerSecond: 0,
        uploadRateBytesPerSecond: 0
    )

    init(
        torrentCount: Int,
        activeCount: Int,
        downloadRateBytesPerSecond: Int64,
        uploadRateBytesPerSecond: Int64
    ) {
        self.torrentCount = torrentCount
        self.activeCount = activeCount
        self.downloadRateBytesPerSecond = downloadRateBytesPerSecond
        self.uploadRateBytesPerSecond = uploadRateBytesPerSecond
    }

    init(torrents: [TorrentSnapshot]) {
        torrentCount = torrents.count
        activeCount = torrents.filter(\.hasTransferActivity).count
        downloadRateBytesPerSecond = ByteCount.saturatingNonNegativeSum(torrents.map(\.downloadRateBytesPerSecond))
        uploadRateBytesPerSecond = ByteCount.saturatingNonNegativeSum(torrents.map(\.uploadRateBytesPerSecond))
    }
}

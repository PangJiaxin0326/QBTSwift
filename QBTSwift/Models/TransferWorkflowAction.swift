import Foundation

enum TransferCopyPayload: String, CaseIterable, Identifiable, Sendable {
    case name
    case infoHash
    case magnetURI
    case torrentID
    case contentPath

    var id: String { rawValue }

    var title: String {
        switch self {
        case .name:
            "Name"
        case .infoHash:
            "Info Hash"
        case .magnetURI:
            "Magnet Link"
        case .torrentID:
            "Torrent ID"
        case .contentPath:
            "Content Path"
        }
    }
}

enum TorrentQueueMove: String, CaseIterable, Identifiable, Sendable {
    case top
    case up
    case down
    case bottom

    var id: String { rawValue }

    var title: String {
        switch self {
        case .top:
            "Move to Top"
        case .up:
            "Move Up"
        case .down:
            "Move Down"
        case .bottom:
            "Move to Bottom"
        }
    }
}


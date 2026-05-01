import Foundation

struct ExternalTorrentOpenRouter: Sendable {
    enum Route: Equatable, Sendable {
        case magnet(URL)
        case torrentFile(URL)
    }

    func route(for url: URL) -> Route? {
        if url.scheme?.lowercased() == "magnet" {
            return .magnet(url)
        }

        guard url.isFileURL else {
            return nil
        }

        guard url.pathExtension.caseInsensitiveCompare("torrent") == .orderedSame else {
            return nil
        }

        return .torrentFile(url)
    }

    func canOpen(_ url: URL) -> Bool {
        route(for: url) != nil
    }
}

import Foundation

extension NetworkPreferences {
    func proxyConfiguration(for use: NetworkProxyUse) -> NetworkProxyConfiguration? {
        guard shouldUseProxy(for: use), proxyKind != .none else {
            return nil
        }

        let trimmedHost = proxyHost.trimmingCharacters(in: .whitespacesAndNewlines)
        guard trimmedHost.isEmpty == false, (1...65_535).contains(proxyPort) else {
            return nil
        }

        switch proxyKind {
        case .none:
            return nil
        case .http:
            return .http(host: trimmedHost, port: proxyPort)
        case .socks5:
            return .socks5(host: trimmedHost, port: proxyPort)
        }
    }

    func shouldUseProxy(for use: NetworkProxyUse) -> Bool {
        switch use {
        case .generalRequests:
            useProxyForGeneralRequests
        case .rss:
            useProxyForRSS
        case .bitTorrent:
            useProxyForBitTorrent
        }
    }
}

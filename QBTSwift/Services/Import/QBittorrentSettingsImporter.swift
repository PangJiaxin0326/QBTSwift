import Foundation

struct QBittorrentSettingsImporter {
    func importPreferences(from data: Data, defaults: AppPreferences) -> AppPreferences {
        guard let text = String(data: data, encoding: .utf8) else {
            return defaults
        }

        let values = Self.keyValues(from: text)
        var preferences = defaults

        if let savePath = values["Downloads\\SavePath"], savePath.isEmpty == false {
            preferences.downloads.defaultSavePath = savePath
        }

        if let startInPause = values["Downloads\\StartInPause"] {
            preferences.downloads.startTransfersAfterAdding = Self.bool(from: startInPause) == false
        }

        if let confirmDelete = values["General\\ConfirmTorrentDeletion"] {
            preferences.confirmations.confirmTorrentRemoval = Self.bool(from: confirmDelete)
        }

        if let proxyEnabled = values["Connection\\Proxy\\Enabled"] {
            preferences.network.useProxy = Self.bool(from: proxyEnabled)
        }

        if let proxyType = values["Network\\Proxy\\Type"] {
            preferences.network.proxyKind = Self.proxyKind(from: proxyType)
        }

        if let proxyHost = values["Connection\\Proxy\\Host"] {
            preferences.network.proxyHost = proxyHost
        }
        if let proxyHost = values["Network\\Proxy\\IP"] {
            preferences.network.proxyHost = proxyHost
        }

        if let proxyPort = values["Network\\Proxy\\Port"] ?? values["Connection\\Proxy\\Port"],
           let port = Self.port(from: proxyPort) {
            preferences.network.proxyPort = port
        }

        if let useProxyForBT = values["Network\\Proxy\\Profiles\\BitTorrent"] {
            preferences.network.useProxyForBitTorrent = Self.bool(from: useProxyForBT)
        }
        if let useProxyForRSS = values["Network\\Proxy\\Profiles\\RSS"] {
            preferences.network.useProxyForRSS = Self.bool(from: useProxyForRSS)
        }
        if let useProxyForGeneral = values["Network\\Proxy\\Profiles\\Misc"] {
            preferences.network.useProxyForGeneralRequests = Self.bool(from: useProxyForGeneral)
        }
        if let listenPort = values["BitTorrent\\Session\\Port"], let port = Self.port(from: listenPort) {
            preferences.network.listenPort = port
        }
        if let maximumConnections = values["BitTorrent\\Session\\MaxConnections"],
           let count = Self.positiveInt(from: maximumConnections) {
            preferences.advanced.maximumConnections = count
        }
        if let enableDHT = values["BitTorrent\\Session\\DHT"], enableDHT.isEmpty == false {
            preferences.advanced.enableDHT = Self.bool(from: enableDHT)
        }
        if let enableLSD = values["BitTorrent\\Session\\LSD"], enableLSD.isEmpty == false {
            preferences.advanced.enableLSD = Self.bool(from: enableLSD)
        }

        return preferences
    }

    private static func keyValues(from text: String) -> [String: String] {
        var values: [String: String] = [:]

        for line in text.split(whereSeparator: \.isNewline) {
            let trimmed = line.trimmingCharacters(in: .whitespacesAndNewlines)
            guard trimmed.isEmpty == false, trimmed.hasPrefix("#") == false, trimmed.hasPrefix("[") == false else {
                continue
            }

            let parts = trimmed.split(separator: "=", maxSplits: 1).map(String.init)
            guard parts.count == 2 else {
                continue
            }

            values[parts[0].trimmingCharacters(in: .whitespacesAndNewlines)] = parts[1].trimmingCharacters(in: .whitespacesAndNewlines)
        }

        return values
    }

    private static func port(from value: String) -> Int? {
        guard let port = Int(value), (1...65_535).contains(port) else {
            return nil
        }

        return port
    }

    private static func positiveInt(from value: String) -> Int? {
        guard let count = Int(value), count > 0 else {
            return nil
        }

        return count
    }

    private static func bool(from value: String) -> Bool {
        ["true", "1", "yes"].contains(value.trimmingCharacters(in: .whitespacesAndNewlines).lowercased())
    }

    private static func proxyKind(from value: String) -> TorrentProxyKind {
        switch value.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() {
        case "1", "http":
            .http
        case "2", "socks5":
            .socks5
        default:
            .none
        }
    }
}
